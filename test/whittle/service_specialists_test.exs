defmodule Whittle.ServiceSpecialistsTest do
  # It changes a setting in WHITTLE_HOME.
  use ExUnit.Case, async: false
  alias Whittle.{CLI, Coordinator.Decision, Coordinator.Result, Preflight, Service, TestEnv}
  alias Whittle.Service.Specialists

  setup do
    TestEnv.home("serve specialists", models: [])

    server =
      start_supervised!({Bandit, plug: {Whittle.ServiceOpenAITest.Fake, self()}, port: 0, ip: :loopback, startup_log: false})

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:#{port}/v1", model: "served-big")
    :ok
  end

  # Nothing's decided or answered by a real model: the test says what each gives.
  defp sure(source \\ :rule), do: fn _, _ -> %Decision{model: "timezone", source: source} end
  defp answers(result), do: fn _, _ -> result end
  defp checked, do: answers({:ok, %Result{text: "It's 3:04 PM in Tokyo.", by: "timezone", verified: true}})

  defp ask(asked, opts) do
    conn = %{Plug.Test.conn(:post, "/v1/chat/completions", JSON.encode!(asked)) | host: "127.0.0.1"}
    conn |> Plug.Conn.put_req_header("authorization", "Bearer " <> Service.key()) |> Service.call(opts)
  end

  defp said(text \\ "what time is it in Tokyo"), do: %{model: "whittle", messages: [%{role: "user", content: text}]}

  defp passed?(conn) do
    assert conn.status == 200
    assert Plug.Conn.get_resp_header(conn, "x-whittle-model") == []
    assert_received {:large, _, _}
    true
  end

  test "it's off until the person turns it on, and whittle check says which" do
    refute Specialists.on?()
    assert passed?(ask(said(), decide: sure(), answer: checked()))
    assert Preflight.shown(Preflight.parts()) =~ "Small models first in whittle serve: Off."

    assert {:ok, on} = CLI.command(["serve", "specialists", "on"])
    assert on =~ "To stop that"
    assert Specialists.on?()
    assert CLI.command(["serve", "specialists"]) == {:ok, on}
    assert Preflight.shown(Preflight.parts()) =~ "Small models first in whittle serve: On"

    assert {:ok, _} = CLI.command(["serve", "specialists", "off"])
    refute Specialists.on?()
  end

  describe "once it's on" do
    setup do
      Specialists.set(true)
      :ok
    end

    test "a checked answer comes back as a chat completion, named for the small model" do
      conn = ask(said(), decide: sure(), answer: checked())
      assert conn.status == 200
      assert Plug.Conn.get_resp_header(conn, "x-whittle-model") == ["timezone"]

      assert %{
               "id" => "chatcmpl-" <> _,
               "object" => "chat.completion",
               "created" => created,
               "model" => "whittle/timezone",
               "choices" => [%{"index" => 0, "message" => message, "finish_reason" => "stop"}]
             } = JSON.decode!(conn.resp_body)

      assert is_integer(created)
      assert message == %{"role" => "assistant", "content" => "It's 3:04 PM in Tokyo."}
      refute_received {:large, _, _}
    end

    test "it streams one, as the large model's server would" do
      conn = ask(Map.put(said(), :stream, true), decide: sure(:laya), answer: checked())
      assert conn.status == 200
      assert conn.state == :chunked
      assert ["text/event-stream" <> _] = Plug.Conn.get_resp_header(conn, "content-type")
      assert Plug.Conn.get_resp_header(conn, "x-whittle-model") == ["timezone"]

      ["data: [DONE]" | parts] = conn.resp_body |> String.split("\n\n", trim: true) |> Enum.reverse()
      [first, last] = parts |> Enum.reverse() |> Enum.map(&JSON.decode!(String.trim_leading(&1, "data: ")))

      assert %{"object" => "chat.completion.chunk", "model" => "whittle/timezone"} = first

      assert [%{"delta" => %{"role" => "assistant", "content" => "It's 3:04 PM in Tokyo."}, "finish_reason" => nil}] =
               first["choices"]

      assert [%{"delta" => %{}, "finish_reason" => "stop"}] = last["choices"]
      assert first["id"] == last["id"]
      refute_received {:large, _, _}
    end

    test "a request with tools goes to the large model, unless it says not to use them" do
      tools = [%{type: "function", function: %{name: "time", parameters: %{}}}]
      assert passed?(ask(Map.put(said(), :tools, tools), decide: sure(), answer: checked()))

      conn = ask(said() |> Map.put(:tools, tools) |> Map.put(:tool_choice, "none"), decide: sure(), answer: checked())
      assert Plug.Conn.get_resp_header(conn, "x-whittle-model") == ["timezone"]
    end

    test "an answer nothing checked, a proposal, or one handed back goes to the large model" do
      for result <- [
            {:ok, %Result{text: "Maybe 3 PM.", by: "timezone", verified: false}},
            {:ok, %Result{text: "Not run", by: "timezone", verified: true, proposal: %{action: "x"}}},
            {:escalate, [], "timezone couldn't answer it"},
            {:error, "no such model"}
          ] do
        assert passed?(ask(said(), decide: sure(), answer: answers(result)))
      end
    end

    test "only a sure decision, about a short request that's the person's, is tried" do
      never = fn _, _ -> flunk("nothing was to be answered") end

      for source <- [:claim, :router, :none] do
        assert passed?(ask(said(), decide: sure(source), answer: never))
      end

      assert passed?(ask(said(), decide: fn _, _ -> %Decision{model: nil, source: :none} end, answer: never))
      assert passed?(ask(said(String.duplicate("word ", 50)), decide: sure(), answer: never))
      assert passed?(ask(said("see `date`"), decide: sure(), answer: never))

      last_not_theirs = %{model: "whittle", messages: [%{role: "user", content: "hi"}, %{role: "assistant", content: "hello"}]}
      assert passed?(ask(last_not_theirs, decide: sure(), answer: never))

      # A follow-up needs what came before it.
      follow_up = %{
        model: "whittle",
        messages: [
          %{role: "user", content: "what time is it in Lisbon"},
          %{role: "assistant", content: "14:00"},
          %{role: "user", content: "and in Tokyo?"}
        ]
      }

      assert passed?(ask(follow_up, decide: sure(), answer: never))
    end

    test "system messages don't make it a follow-up" do
      first = %{
        model: "whittle",
        messages: [%{role: "system", content: "be brief"}, %{role: "user", content: "what time is it in Tokyo"}]
      }

      conn = ask(first, decide: sure(), answer: checked())
      assert Plug.Conn.get_resp_header(conn, "x-whittle-model") != []
    end

    test "a model that fails on the way goes to the large model" do
      assert passed?(ask(said(), decide: sure(), answer: fn _, _ -> raise "boom" end))
    end
  end
end
