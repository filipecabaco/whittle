defmodule Whittle.ACPPiTest do
  # Pi is started as a program, which is told where to note things.
  use ExUnit.Case, async: false
  alias Whittle.ACP
  alias Whittle.ACP.{Pi, Store}

  setup do
    log = Path.join(System.tmp_dir!(), "fake pi #{System.unique_integer([:positive])}.log")
    exts = Path.join(System.tmp_dir!(), "whittle acp 337")

    Whittle.TestEnv.put(%{
      "WHITTLE_PI" => Path.expand("test/support/fake_pi.mjs"),
      "FAKE_PI_LOG" => log,
      "WHITTLE_ACP_TMP" => exts
    })

    on_exit(fn ->
      File.rm_rf(exts)
      File.rm(log)
    end)

    Process.flag(:trap_exit, true)
    {:ok, log: log}
  end

  defp start(answer \\ fn _, main -> send(main, {:update, self(), ACP.text("small")}) end, sort \\ fn _ -> nil end) do
    test = self()
    ACP.new(fn line -> send(test, {:sent, JSON.decode!(line)}) end, answer, pi: true, sort: sort)
  end

  defp say(s, m), do: ACP.handle({:line, JSON.encode!(Map.put(m, :jsonrpc, "2.0"))}, s)

  # Passes on what Pi says until the client is sent what's wanted.
  defp until(s, want, seen \\ []) do
    receive do
      {:sent, m} -> if want.(m), do: {s, Enum.reverse([m | seen])}, else: until(s, want, [m | seen])
      {port, _} = m when is_port(port) -> until(ACP.handle(m, s), want, seen)
      {kind, _, _} = m when kind in [:update, :ask, :pending] -> until(ACP.handle(m, s), want, seen)
      {:EXIT, _, _} = m -> until(ACP.handle(m, s), want, seen)
    after
      5000 -> flunk("never sent what was wanted; sent #{inspect(Enum.reverse(seen))}")
    end
  end

  defp session(s, params \\ %{}) do
    s = say(s, %{id: 0, method: "initialize", params: %{protocolVersion: 1}})
    assert_receive {:sent, %{"id" => 0, "result" => %{"agentCapabilities" => caps}}}

    assert %{
             "loadSession" => true,
             "mcpCapabilities" => %{"http" => true},
             "sessionCapabilities" => %{"additionalDirectories" => %{}}
           } = caps

    s =
      say(s, %{
        id: 1,
        method: "session/new",
        params: Map.merge(%{cwd: System.tmp_dir!() |> Path.expand(), mcpServers: []}, params)
      })

    {s, sent} = until(s, &(&1["id"] == 1))
    %{"result" => %{"sessionId" => id} = r} = List.last(sent)
    {s, id, r}
  end

  defp prompt(s, id, text, n \\ 2),
    do: say(s, %{id: n, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: text}]}})

  defp updates(sent), do: for(%{"method" => "session/update", "params" => %{"update" => u}} <- sent, do: u)

  defp logged(log), do: log |> File.read!() |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1)

  test "Pi is given the session's MCP servers and folders, privately", %{log: log} do
    servers = [%{name: "yaah ui", url: "http://127.0.0.1:9/mcp", headers: [%{name: "Authorization", value: "Bearer k"}]}]
    {_s, _id, r} = session(start(), %{mcpServers: servers, additionalDirectories: ["/elsewhere", "relative"]})

    assert [%{"id" => "model", "currentValue" => "local/small-one", "options" => [_, %{"value" => "cloud/big"}]}] =
             r["configOptions"]

    [%{"started" => args, "given" => given} | _] = logged(log)
    assert ["--mode", "rpc", "--no-themes", "--extension", ext, "--extension", "builtin:mcp"] = args
    assert String.starts_with?(ext, Whittle.ACP.Pi.folder())
    # Gone once Pi has started, as it held the key.
    refute File.exists?(ext)
    assert given == %{"mcpServers" => JSON.decode!(JSON.encode!(servers)), "directories" => ["/elsewhere"]}
    # The key isn't on the command line, and the file it was in is only theirs.
    refute Enum.any?(args, &(&1 =~ "Bearer"))
  end

  test "the keys aren't put in a folder someone else could have made, or that leads elsewhere", %{log: log} do
    base = Path.join(System.tmp_dir!(), "acp elsewhere #{System.unique_integer([:positive])}")
    theirs = Path.join(base, "theirs")
    File.mkdir_p!(theirs)
    File.ln_s!(theirs, Path.join(base, "whittle"))
    on_exit(fn -> File.rm_rf!(base) end)
    Whittle.TestEnv.put(%{"WHITTLE_ACP_TMP" => Path.join([base, "whittle", "acp"])})

    s = say(start(), %{id: 0, method: "initialize", params: %{protocolVersion: 1}})
    servers = [%{name: "x", url: "http://127.0.0.1:9/mcp", headers: [%{name: "Authorization", value: "Bearer k"}]}]
    say(s, %{id: 1, method: "session/new", params: %{cwd: System.tmp_dir!(), mcpServers: servers}})

    assert_receive {:sent, %{"id" => 1, "error" => %{"message" => "Pi didn't start" <> _}}}
    assert File.ls!(Path.join(theirs, "acp")) == []
    refute File.exists?(log)
  end

  test "a folder of Whittle's own in /private/tmp is only its owner's" do
    dir = Whittle.Models.private_dir!(Path.join(System.tmp_dir!(), "private #{System.unique_integer([:positive])}/acp"))
    on_exit(fn -> File.rm_rf!(Path.dirname(dir)) end)
    assert Bitwise.band(File.stat!(dir).mode, 0o777) == 0o700
    assert Bitwise.band(File.stat!(Path.dirname(dir)).mode, 0o022) == 0
  end

  test "what no small model does goes to Pi, and streams back" do
    {s, id, _} = session(start())
    s = prompt(s, id, "refactor the parser so it streams")
    {_s, sent} = until(s, &(&1["id"] == 2))

    assert %{"result" => %{"stopReason" => "end_turn"}} = List.last(sent)
    us = updates(sent)
    assert Enum.any?(us, &match?(%{"sessionUpdate" => "agent_thought_chunk", "content" => %{"text" => "thinking"}}, &1))

    assert %{"sessionUpdate" => "tool_call", "toolCallId" => "t1", "title" => "Run ls -la", "kind" => "execute"} =
             Enum.find(us, &(&1["sessionUpdate"] == "tool_call"))

    assert %{"status" => "completed", "content" => [%{"content" => %{"text" => "a.txt"}}]} =
             Enum.find(us, &(&1["sessionUpdate"] == "tool_call_update"))

    assert Enum.any?(us, &match?(%{"sessionUpdate" => "agent_message_chunk", "content" => %{"text" => "xxxxx"}}, &1))
  end

  test "what a small model does stays with it, and /large sends it to Pi anyway", %{log: log} do
    {s, id, _} = session(start(fn _, main -> send(main, {:update, self(), ACP.text("UTC 20:00")}) end))
    s = prompt(s, id, "what time is 12pm in san francisco in UTC")
    {s, sent} = until(s, &(&1["id"] == 2))
    assert Enum.any?(updates(sent), &match?(%{"content" => %{"text" => "UTC 20:00"}}, &1))
    refute Enum.any?(logged(log), &match?(%{"command" => %{"type" => "prompt"}}, &1))

    s = prompt(s, id, "/large what time is 12pm in san francisco in UTC", 3)
    {_s, _} = until(s, &(&1["id"] == 3))

    assert Enum.any?(
             logged(log),
             &match?(%{"command" => %{"type" => "prompt", "message" => "what time is 12pm in san francisco in UTC"}}, &1)
           )
  end

  test "which takes it" do
    s = %{pi: true, sort: fn _ -> nil end}
    t = fn text -> [%{"type" => "text", "text" => text}] end
    assert ACP.route(t.("what time is 3pm in tokyo in lisbon"), s) == :small
    assert {:pi, "refactor the parser", []} = ACP.route(t.("refactor the parser"), s)
    assert ACP.route(t.("/docker which are running"), s) == :small
    assert {:pi, "/compact", []} = ACP.route(t.("/compact"), s)
    assert {:pi, "explain", []} = ACP.route(t.("/large explain"), s)

    assert {:pi, "look\n\nAttached file:///a.txt:\n```\nhi\n```", []} =
             ACP.route(t.("look") ++ [%{"type" => "resource", "resource" => %{"uri" => "file:///a.txt", "text" => "hi"}}], s)

    image = %{"type" => "image", "data" => "AA==", "mimeType" => "image/png"}
    assert {:pi, "what's this", [%{type: "image"}]} = ACP.route(t.("what's this") ++ [image], s)
    # A small model is asked only about what isn't plain.
    assert ACP.route(t.("is my laptop nearly out of juice"), %{s | sort: fn _ -> "mac" end}) == :small
    # Without Pi, small models take everything, as before.
    assert ACP.route(t.("refactor the parser"), %{s | pi: false}) == :small
  end

  test "it can be stopped, and Pi's questions go to the person" do
    {s, id, _} = session(start())
    s = prompt(s, id, "refactor the parser, but wait for me")
    {s, sent} = until(s, &(&1["method"] == "session/request_permission"))
    %{"id" => asked, "params" => %{"toolCall" => %{"title" => "Go on?"}}} = List.last(sent)
    s = say(s, %{id: asked, result: %{outcome: %{outcome: "selected", optionId: "yes"}}})
    {s, sent} = until(s, &(&1["id"] == 2))
    assert %{"result" => %{"stopReason" => "end_turn"}} = List.last(sent)

    s = prompt(s, id, "refactor the tests, but wait again", 3)
    {s, _} = until(s, &(&1["method"] == "session/request_permission"))
    s = say(s, %{method: "session/cancel", params: %{sessionId: id}})
    {_s, sent} = until(s, &(&1["id"] == 3))
    assert %{"result" => %{"stopReason" => "cancelled"}} = List.last(sent)
  end

  test "the model can be chosen" do
    {s, id, _} = session(start())
    s = say(s, %{id: 9, method: "session/set_config_option", params: %{sessionId: id, configId: "model", value: "cloud/big"}})
    {s, sent} = until(s, &(&1["id"] == 9))
    assert %{"result" => %{"configOptions" => [_]}} = List.last(sent)
    s = say(s, %{id: 10, method: "session/set_config_option", params: %{sessionId: id, configId: "model", value: "nope"}})
    {_s, sent} = until(s, &(&1["id"] == 10))
    assert %{"error" => _} = List.last(sent)
  end

  test "a session can be opened again, and is listed", %{log: log} do
    {s, id, _} = session(start())
    s = prompt(s, id, "refactor the parser")
    {_s, _} = until(s, &(&1["id"] == 2))
    assert %{"title" => "refactor the parser", "file" => "/tmp/fake-session.jsonl"} = Store.find(id)

    s2 = start()
    s2 = say(s2, %{id: 0, method: "initialize", params: %{protocolVersion: 1}})
    s2 = say(s2, %{id: 4, method: "session/list", params: %{}})
    assert_receive {:sent, %{"id" => 4, "result" => %{"sessions" => sessions}}}
    assert Enum.any?(sessions, &(&1["sessionId"] == id and &1["title"] == "refactor the parser"))

    s2 = say(s2, %{id: 5, method: "session/load", params: %{sessionId: id, cwd: "/tmp", mcpServers: []}})
    {_s2, sent} = until(s2, &(&1["id"] == 5))
    us = updates(sent)
    assert Enum.any?(us, &match?(%{"sessionUpdate" => "user_message_chunk", "content" => %{"text" => "earlier question"}}, &1))
    assert Enum.any?(us, &match?(%{"sessionUpdate" => "agent_message_chunk", "content" => %{"text" => "earlier answer"}}, &1))
    assert Enum.any?(logged(log), &match?(%{"started" => [_, _, _, _, _, "--session", "/tmp/fake-session.jsonl"]}, &1))

    say(s2, %{id: 6, method: "session/load", params: %{sessionId: "nope", cwd: "/tmp", mcpServers: []}})
    assert_receive {:sent, %{"id" => 6, "error" => _}}
  end

  test "long lines arrive whole" do
    {s, id, _} = session(start())
    s = prompt(s, id, "refactor it into a long one")
    {_s, sent} = until(s, &(&1["id"] == 2))
    assert Enum.any?(updates(sent), &match?(%{"content" => %{"text" => t}} when byte_size(t) == 2_000_000, &1))
  end

  test "Pi's tools get plain titles" do
    assert Pi.title("read", %{"path" => "lib/a.ex"}) == "Read lib/a.ex"
    assert Pi.title("mcp__yaah-ui__ui_render", %{}) == "yaah-ui: ui_render"
    assert Pi.title("grep", %{"pattern" => "TODO"}) == "Grep TODO"
    assert Pi.title("other", %{}) == "other"
  end
end
