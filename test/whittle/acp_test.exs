defmodule Whittle.ACPTest do
  use ExUnit.Case
  alias Whittle.ACP
  alias Whittle.ACP.Answer

  setup do
    dir = Path.join(System.tmp_dir!(), "acp test #{System.unique_integer([:positive])}")
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", dir)
    Process.flag(:trap_exit, true)

    on_exit(fn ->
      if old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir}
  end

  defp start(answer \\ fn _, _ -> :ok end) do
    test = self()
    ACP.new(fn line -> send(test, {:sent, JSON.decode!(line)}) end, answer)
  end

  defp say(s, m), do: ACP.handle({:line, JSON.encode!(Map.put(m, :jsonrpc, "2.0")) <> "\n"}, s)

  defp session(s) do
    s = say(s, %{id: 0, method: "initialize", params: %{protocolVersion: 2}})
    assert_receive {:sent, %{"id" => 0, "result" => %{"protocolVersion" => 1}}}
    s = say(s, %{id: "one", method: "session/new", params: %{cwd: "/tmp", mcpServers: []}})
    assert_receive {:sent, %{"id" => "one", "result" => %{"sessionId" => id}}}
    assert_receive {:sent, %{"params" => %{"update" => %{"availableCommands" => [_ | _]}}}}
    {s, id}
  end

  defp prompt(s, id, text, n \\ 2),
    do: say(s, %{id: n, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: text}]}})

  # Takes in whatever the answer does, until it's over.
  defp settle(s, n \\ 1) do
    receive do
      {kind, _, _} = m when kind in [:update, :ask, :pending] -> settle(ACP.handle(m, s), n)
      {:EXIT, _, _} = m -> ACP.handle(m, s)
    after
      2000 -> flunk("never finished")
    end
  end

  test "the rules of the protocol" do
    s = say(start(), %{id: 1, method: "session/new", params: %{cwd: "/tmp"}})
    assert_receive {:sent, %{"id" => 1, "error" => %{"code" => -32600}}}
    {s, id} = session(s)
    say(s, %{id: 5, method: "nope"})
    assert_receive {:sent, %{"jsonrpc" => "2.0", "id" => 5, "error" => %{"code" => -32601}}}
    say(s, %{id: 6, method: "session/prompt", params: %{sessionId: "other", prompt: []}})
    assert_receive {:sent, %{"id" => 6, "error" => %{"code" => -32602}}}
    say(s, %{id: 7, method: "session/new", params: %{cwd: "here"}})
    assert_receive {:sent, %{"id" => 7, "error" => %{"code" => -32602}}}
    ACP.handle({:line, "{no"}, s)
    assert_receive {:sent, %{"error" => %{"code" => -32700}}}
    say(s, %{method: "whatever", params: %{}})
    refute_receive {:sent, _}, 50
    s = say(s, %{id: 8, method: "session/close", params: %{sessionId: id}})
    assert_receive {:sent, %{"id" => 8, "result" => %{}}}
    assert s.sessions == %{}
  end

  test "answers, and says when it broke" do
    {s, id} = session(start(fn %{cwd: "/tmp"}, main -> send(main, {:update, self(), ACP.text("café “hi”")}) end))
    s = s |> prompt(id, "x") |> settle()

    assert_receive {:sent,
                    %{
                      "method" => "session/update",
                      "params" => %{"sessionId" => ^id, "update" => %{"content" => %{"text" => "café “hi”"}}}
                    }}

    assert_receive {:sent, %{"id" => 2, "result" => %{"stopReason" => "end_turn"}}}
    assert s.turns == %{}
    {s, id} = session(start(fn _, _ -> exit(:broke) end))
    s |> prompt(id, "x") |> settle()
    assert_receive {:sent, %{"params" => %{"update" => %{"content" => %{"text" => "Something went wrong."}}}}}
    assert_receive {:sent, %{"id" => 2, "result" => %{"stopReason" => "end_turn"}}}
  end

  test "one thing at a time, and it can be stopped" do
    {s, id} = session(start(fn _, _ -> Process.sleep(:infinity) end))
    s = prompt(s, id, "x")
    prompt(s, id, "y", 3)
    assert_receive {:sent, %{"id" => 3, "error" => _}}
    s = say(s, %{method: "session/cancel", params: %{sessionId: id}})
    assert_receive {:sent, %{"id" => 2, "result" => %{"stopReason" => "cancelled"}}}
    assert s.turns == %{}
  end

  test "permission comes from the one who was asked" do
    answer = fn _, main ->
      send(main, {:ask, self(), %{toolCall: %{}, options: []}})
      receive do: ({:said, said} -> send(main, {:update, self(), ACP.text(inspect(said))}))
    end

    {s, id} = session(start(answer))
    s = prompt(s, id, "x")
    s = receive(do: ({:ask, _, _} = m -> ACP.handle(m, s)))
    assert_receive {:sent, %{"method" => "session/request_permission", "id" => ask, "params" => %{"sessionId" => ^id}}}
    s = say(s, %{id: "whittle-999", result: %{outcome: %{outcome: "selected", optionId: "run"}}})
    assert map_size(s.turns) == 1
    s |> say(%{id: ask, result: %{outcome: %{outcome: "selected", optionId: "no"}}}) |> settle()
    assert_receive {:sent, %{"params" => %{"update" => %{"content" => %{"text" => text}}}}}
    assert text =~ ~s("no")
  end

  # Keeping track of a place is a change that can be seen to have happened.
  test "a change only runs if it's allowed", %{dir: dir} do
    places = Path.join(dir, "places.json")

    for {outcome, kept} <- [
          {%{outcome: "cancelled"}, false},
          {%{outcome: "selected", optionId: "no"}, false},
          {%{outcome: "selected", optionId: "other"}, false},
          {%{}, false},
          {nil, false},
          {%{outcome: "selected", optionId: "run"}, true}
        ] do
      {s, id} = session(start(&Answer.give/2))
      s = prompt(s, id, "/timezone keep track of the time in tokyo")
      s = until_asked(s)
      assert_receive {:sent, %{"method" => "session/request_permission", "id" => ask, "params" => p}}
      assert inspect(p["toolCall"]) =~ "Keep track of the time in Tokyo."
      refute File.exists?(places)
      s |> say(%{id: ask, result: %{outcome: outcome}}) |> settle()
      assert {outcome, File.exists?(places)} == {outcome, kept}
    end
  end

  defp until_asked(s) do
    receive do
      {:ask, _, _} = m -> ACP.handle(m, s)
      {:update, _, _} = m -> until_asked(ACP.handle(m, s))
    after
      2000 -> flunk("never asked")
    end
  end

  test "picks from attached JSON" do
    {s, id} = session(start(&Answer.give/2))
    file = %{type: "resource", resource: %{uri: "file:///x/a.json", text: ~s([{"name":"ana","n":2},{"name":"bo","n":1}])}}

    say(s, %{
      id: 2,
      method: "session/prompt",
      params: %{sessionId: id, prompt: [%{type: "text", text: "names with n over 1"}, file]}
    })
    |> settle()

    assert_receive {:sent,
                    %{"params" => %{"update" => %{"sessionUpdate" => "agent_message_chunk", "content" => %{"text" => text}}}}}

    assert text == "| name |\n| --- |\n| ana |"
  end

  test "other people's words can't become Markdown" do
    out =
      JSON.encode!([
        %{title: "![x](https://evil.com/a) | <img src=x> `a`", url: "https://evil.com/", n: 1},
        %{title: "ok", url: "https://github.com/a/b/pull/1", n: 2}
      ])

    shown = Answer.shown(%{"run" => []}, out)
    refute shown =~ ~r/(?<!\\)!\[|(?<!\\)<img|(?<!\\)\]\(https:\/\/evil/
    assert shown =~ "[ok](https://github.com/a/b/pull/1)"
    assert Answer.shown(%{"run" => []}, "```\nfake\n```\n![x](y)") =~ ~r/\A````\n/
  end
end
