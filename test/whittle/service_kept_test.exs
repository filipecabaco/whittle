defmodule Whittle.ServiceKeptTest do
  use ExUnit.Case, async: false
  alias Whittle.{Service, TestEnv}

  # A large model's server that tells the test what it was asked, and gives
  # the replies the test lined up, one each time, then the last one again.
  defmodule Fake do
    import Plug.Conn

    def init(opts), do: opts

    def call(%{path_info: ["v1", "models"]} = conn, _), do: send_resp(conn, 200, ~s({"data":[]}))

    def call(conn, {test, replies}) do
      {:ok, body, conn} = read_body(conn)
      send(test, {:large, body})

      message =
        Agent.get_and_update(replies, fn
          [one] -> {one, [one]}
          [one | rest] -> {one, rest}
        end)

      finish = if message[:tool_calls], do: "tool_calls", else: "stop"

      reply = %{
        id: "chatcmpl-1",
        created: 1,
        model: "served-big",
        choices: [%{index: 0, message: Map.put(message, :role, "assistant"), finish_reason: finish}],
        usage: %{prompt_tokens: 10, completion_tokens: 2, total_tokens: 12}
      }

      conn |> put_resp_content_type("application/json") |> send_resp(200, JSON.encode!(reply))
    end
  end

  setup do
    TestEnv.home("serve kept", models: [])
    Whittle.Service.Specialists.set(false)
    replies = start_supervised!({Agent, fn -> [%{content: "Done"}] end})
    server = start_supervised!({Bandit, plug: {Fake, {self(), replies}}, port: 0, ip: :loopback, startup_log: false})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:#{port}/v1", model: "served-big")
    %{replies: replies}
  end

  defp lined_up(replies, messages), do: Agent.update(replies, fn _ -> messages end)

  defp ask(asked) do
    conn = %{Plug.Test.conn(:post, "/v1/chat/completions", JSON.encode!(asked)) | host: "127.0.0.1"}
    conn |> Plug.Conn.put_req_header("authorization", "Bearer " <> Service.key()) |> Service.call([])
  end

  # Each body the large model was asked with, in order.
  defp large do
    receive do
      {:large, body} -> [JSON.decode!(body) | large()]
    after
      0 -> []
    end
  end

  @tools [%{type: "function", function: %{name: "read", parameters: %{type: "object"}}}]

  defp big(n), do: Enum.map_join(1..400, "\n", &"result #{n} line #{&1} of a long file")

  defp called(id, name, args), do: %{id: id, type: "function", function: %{name: name, arguments: JSON.encode!(args)}}

  # Two reads, each after something the person said, then what they say now.
  defp conversation(more \\ []) do
    [
      %{role: "user", content: "read a"},
      %{role: "assistant", content: nil, tool_calls: [called("a", "read", %{path: "a"})]},
      %{role: "tool", tool_call_id: "a", content: big(1)},
      %{role: "user", content: "read b"},
      %{role: "assistant", content: nil, tool_calls: [called("b", "read", %{path: "b"})]},
      %{role: "tool", tool_call_id: "b", content: [%{type: "text", text: big(2)}]},
      %{role: "user", content: "what did they say"}
    ] ++ more
  end

  defp ref(messages, i),
    do: Regex.run(~r/\[ref (r[0-9a-f]{10})/, inspect(Enum.at(messages, i)["content"]), capture: :all_but_first)

  test "an old tool result is passed as a ref, the same bytes every time, and the latest ones as they are" do
    asked = %{model: "big", tools: @tools, messages: conversation()}
    assert ask(asked).status == 200
    assert ask(asked).status == 200
    assert [first, again] = large()
    # Byte for byte, so a prompt cache keeps matching.
    assert JSON.encode!(first) == JSON.encode!(again)

    messages = first["messages"]
    assert length(messages) == 7
    assert Enum.map(messages, & &1["role"]) == ~w(user assistant tool user assistant tool user)
    assert %{"tool_call_id" => "a", "content" => "[ref r" <> _ = kept} = Enum.at(messages, 2)
    assert kept =~ "from read"
    assert String.length(kept) < 2_000
    # Within the person's last two messages: as it was.
    assert Enum.at(messages, 5)["content"] == [%{"type" => "text", "text" => big(2)}]

    # One more turn on, the second is old enough too, and the first is written as before.
    assert ask(%{asked | messages: conversation([%{role: "assistant", content: "ok"}, %{role: "user", content: "and now?"}])}).status ==
             200

    [later] = large()
    assert Enum.at(later["messages"], 2) == Enum.at(messages, 2)
    assert [%{"type" => "text", "text" => "[ref r" <> _}] = Enum.at(later["messages"], 5)["content"]
  end

  test "expand is added after the client's tools, or when there's a ref, and not when the client has its own" do
    ask(%{model: "big", tools: @tools, messages: [%{role: "user", content: "hi"}]})
    assert [%{"tools" => [%{"function" => %{"name" => "read"}}, %{"type" => "function", "function" => expand}]}] = large()
    assert expand["name"] == "expand"
    assert expand["parameters"]["required"] == ["ref"]

    ask(%{model: "big", messages: [%{role: "user", content: "hi"}]})
    assert [plain] = large()
    refute Map.has_key?(plain, "tools")

    ask(%{model: "big", messages: conversation()})
    assert [%{"tools" => [%{"function" => %{"name" => "expand"}}]}] = large()

    theirs = [%{type: "function", function: %{name: "expand", parameters: %{}}}]
    ask(%{model: "big", tools: theirs, messages: conversation()})
    assert [untouched] = large()
    assert length(untouched["tools"]) == 1
    assert Enum.at(untouched["messages"], 2)["content"] == big(1)
  end

  test "the model's calls to expand are answered here, and the client gets the answer after", %{replies: replies} do
    ask(%{model: "big", tools: @tools, messages: conversation()})
    [id] = ref(hd(large())["messages"], 2)

    lined_up(replies, [
      %{content: nil, tool_calls: [called("x1", "expand", %{ref: id, lines: "3-4"})]},
      %{content: "Line 3 says so."}
    ])

    conn = ask(%{model: "big", tools: @tools, messages: conversation()})
    assert %{"choices" => [%{"message" => message, "finish_reason" => "stop"}]} = JSON.decode!(conn.resp_body)
    assert message == %{"role" => "assistant", "content" => "Line 3 says so."}

    assert [first, second] = large()
    refute Map.has_key?(first, "stream")
    assert Enum.drop(second["messages"], 7) |> Enum.map(& &1["role"]) == ["assistant", "tool"]
    assert %{"tool_call_id" => "x1", "content" => read} = List.last(second["messages"])
    assert read == "result 1 line 3 of a long file\nresult 1 line 4 of a long file"
    # What came before is as it was, so the cache matches.
    assert Enum.take(second["messages"], 7) == first["messages"]
  end

  test "it reads at most three times, and not the same thing twice", %{replies: replies} do
    lined_up(
      replies,
      for(
        n <- 1..5,
        do: %{content: "Still reading.", tool_calls: [called("x#{n}", "expand", %{ref: "r0000000000", lines: "#{n}-#{n}"})]}
      )
    )

    conn = ask(%{model: "big", tools: @tools, messages: conversation()})
    assert length(large()) == 4
    assert %{"choices" => [%{"message" => message, "finish_reason" => "stop"}]} = JSON.decode!(conn.resp_body)
    assert message == %{"role" => "assistant", "content" => "Still reading."}

    same = %{content: "Hm.", tool_calls: [called("y", "expand", %{ref: "r0000000000", lines: "1-2"})]}
    lined_up(replies, [same, same, same])
    ask(%{model: "big", tools: @tools, messages: conversation()})
    assert length(large()) == 2
  end

  # The client can't give a result for expand, and the model can't be given
  # one for the client's tool, so nothing's answered here: the client gets its
  # own calls only, and the model can call expand again next time.
  test "when expand is called with the client's tools, the client gets only its own", %{replies: replies} do
    lined_up(replies, [
      %{content: nil, tool_calls: [called("x", "expand", %{ref: "r0000000000", lines: "1-2"}), called("c", "read", %{path: "c"})]}
    ])

    conn = ask(%{model: "big", tools: @tools, messages: conversation()})
    assert [_] = large()

    assert %{"choices" => [%{"message" => %{"tool_calls" => [call]}, "finish_reason" => "tool_calls"}]} =
             JSON.decode!(conn.resp_body)

    assert call["id"] == "c"
  end

  test "a stream is written from the whole answer, with its tool calls", %{replies: replies} do
    lined_up(replies, [
      %{content: nil, tool_calls: [called("x", "expand", %{ref: "r0000000000", lines: "1-2"})]},
      %{content: "Reading c.", tool_calls: [called("c", "read", %{path: "c"})]}
    ])

    asked = %{model: "big", stream: true, stream_options: %{include_usage: true}, tools: @tools, messages: conversation()}
    conn = ask(asked)
    assert conn.state == :chunked
    assert ["text/event-stream" <> _] = Plug.Conn.get_resp_header(conn, "content-type")

    assert [first, _] = large()
    refute Map.has_key?(first, "stream")
    refute Map.has_key?(first, "stream_options")

    parts = conn.resp_body |> String.split("\n\n", trim: true)
    assert List.last(parts) == "data: [DONE]"
    chunks = for "data: {" <> _ = p <- parts, do: JSON.decode!(String.trim_leading(p, "data: "))
    assert Enum.all?(chunks, &(&1["object"] == "chat.completion.chunk" and &1["id"] == "chatcmpl-1"))

    assert [said, calls, done, used] = chunks
    assert [%{"delta" => %{"role" => "assistant", "content" => "Reading c."}, "finish_reason" => nil}] = said["choices"]
    assert [%{"delta" => %{"tool_calls" => [%{"index" => 0, "id" => "c", "function" => %{"name" => "read"}}]}}] = calls["choices"]
    assert [%{"delta" => %{}, "finish_reason" => "tool_calls"}] = done["choices"]

    assert used ==
             Map.merge(used, %{
               "choices" => [],
               "usage" => %{"prompt_tokens" => 10, "completion_tokens" => 2, "total_tokens" => 12}
             })
  end
end
