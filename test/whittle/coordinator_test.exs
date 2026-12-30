defmodule Whittle.CoordinatorTest do
  use ExUnit.Case
  alias Whittle.{ACP, MCP}
  alias Whittle.Coordinator
  alias Whittle.Coordinator.Decision

  setup do
    Whittle.TestEnv.home("coordinator")
    # A turn's end comes as its exit.
    Process.flag(:trap_exit, true)
    :ok
  end

  # Nothing's asked, nor guessed, unless a test says so.
  defp off, do: [sort: fn _ -> :unsorted end, claim: fn _ -> nil end, words: fn _ -> nil end, learned: []]
  defp decide(request, ctx \\ []), do: Coordinator.decide(request, Keyword.merge(off(), ctx))
  defp never, do: fn r -> flunk("#{r} wasn't to be asked") end

  test "where each answer comes from" do
    assert %Decision{model: "timezone", needs: "none", source: :rule} =
             decide("what time is it in tokyo", sort: never())

    assert %Decision{model: "bluetooth", source: :learned} =
             decide("zz gadget wobble", learned: [{"bluetooth", [[["gadget"], ["wobble"]]]}], sort: never())

    assert %Decision{model: "mac", source: :sort} = decide("zz gadget wobble", sort: fn _ -> "mac" end)
    # With nothing to ask, what it's like is guessed.
    assert %Decision{model: "curl", source: :claim} = decide("zz gadget wobble", sort: nil, claim: fn _ -> "curl" end)
    assert %Decision{model: "plain", source: :router} = decide("zz gadget wobble", words: fn _ -> "plain" end)
    assert %Decision{model: nil, needs: "large", source: :none} = decide("zz gadget wobble")
    # When it couldn't be asked, it's as if there were nothing to ask.
    assert %Decision{model: "curl", source: :claim} = decide("zz gadget wobble", claim: fn _ -> "curl" end)
    # Said to be for none by the sorting model is still none, whatever it's like.
    assert %Decision{model: nil, source: :none} =
             decide("delete the files in the tmp folder",
               sort: fn _ -> nil end,
               claim: fn _ -> "curl" end,
               words: fn _ -> "shell-helper" end
             )
  end

  test "a guess from what it's like isn't taken where there's a larger model to turn to" do
    guess = [words: fn _ -> "plain" end]

    for entry <- [:run, :serve, nil] do
      assert %{model: "plain", source: :router} = decide("zz gadget wobble", [entry: entry] ++ guess)
    end

    for entry <- [:acp, :mcp, :local_agent] do
      assert %{model: nil, source: :none} = decide("zz gadget wobble", [entry: entry] ++ guess)
    end

    assert %{model: "plain"} = decide("zz gadget wobble", [entry: :acp, router: true] ++ guess)
    assert %{model: nil} = decide("zz gadget wobble", [entry: :run, router: false] ++ guess)
    # Asking for something to be written isn't settled by what it's like.
    assert %{model: nil} = decide("give each page a catchy title", [entry: :run] ++ guess)
  end

  test "an excluded model is passed over for what comes next" do
    assert %{model: "docker", source: :sort} =
             decide("what time is it in tokyo", exclude: ["timezone"], sort: fn _ -> "docker" end)

    assert %{model: "curl", source: :claim} =
             decide("zz gadget wobble",
               exclude: ["docker"],
               sort: fn _ -> "docker" end,
               claim: fn _ -> "curl" end
             )

    assert %{model: "mac", source: :sort} = decide("zz gadget wobble", exclude: ["docker"], sort: fn _ -> "mac" end)

    assert %{model: nil, source: :none} =
             decide("zz gadget wobble", exclude: ["mac", "plain"], sort: fn _ -> "mac" end, words: fn _ -> "plain" end)
  end

  test "JSON to pick from goes to the model that picks from it" do
    assert %{model: "jq", source: :rule} = decide("names over 30", data: ~s([{"n": 1}]), sort: never())
    assert %{model: "mac"} = decide("names over 30", data: "not json", sort: fn _ -> "mac" end)
    assert %{model: "mac"} = decide("names over 30", data: ~s([1]), exclude: ["jq"], sort: fn _ -> "mac" end)
  end

  # Each sends the test what it was asked, so it can be counted.
  defp counted(said) do
    test = self()
    fn r -> tap(said, fn _ -> send(test, {:decided, r}) end) end
  end

  defp once(request) do
    assert_received {:decided, ^request}
    refute_received {:decided, _}
  end

  test "an ACP prompt is decided once, and what was decided is what answers" do
    test = self()

    s =
      ACP.new(fn line -> send(test, {:sent, JSON.decode!(line)}) end, &ACP.Answer.give/2, sort: counted("timezone"))

    s = ACP.handle({:line, JSON.encode!(%{jsonrpc: "2.0", id: 0, method: "initialize", params: %{protocolVersion: 1}})}, s)
    new = %{jsonrpc: "2.0", id: 1, method: "session/new", params: %{cwd: "/tmp", mcpServers: []}}
    s = ACP.handle({:line, JSON.encode!(new)}, s)
    assert_receive {:sent, %{"id" => 1, "result" => %{"sessionId" => id}}}

    prompt = %{
      jsonrpc: "2.0",
      id: 2,
      method: "session/prompt",
      params: %{sessionId: id, prompt: [%{type: "text", text: "zz wobble"}]}
    }

    s = ACP.handle({:line, JSON.encode!(prompt)}, s)
    settle(s)
    assert_receive {:sent, %{"id" => 2, "result" => %{"stopReason" => "end_turn"}}}
    once("zz wobble")
  end

  defp settle(s) do
    receive do
      {kind, _, _} = m when kind in [:update, :ask, :pending, :stop_reason, :kept, :given, :told] -> settle(ACP.handle(m, s))
      {:EXIT, _, _} = m -> ACP.handle(m, s)
    after
      2000 -> flunk("never finished")
    end
  end

  test "an MCP call is decided once, and the model decided is the one asked" do
    test = self()
    ask = fn {_, model, _} -> tap({:ok, "fine"}, fn _ -> send(test, {:asked, model}) end) end
    ctx = [sort: counted("plain")]

    line = fn name ->
      JSON.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: %{request: "zz wobble"}}})
    end

    assert %{result: %{isError: false, structuredContent: %{model: "plain"}}} = MCP.handle(line.("small_model"), ask, ctx)
    assert_received {:asked, "plain"}
    once("zz wobble")

    assert %{result: %{structuredContent: %{model: "plain", source: :sort}}} = MCP.handle(line.("pick_model"), ask, ctx)
    once("zz wobble")

    # Its own tool names the model, so nothing's decided.
    MCP.handle(line.("plain"), ask, ctx)
    assert_received {:asked, "plain"}
    refute_received {:decided, _}
  end

  test "local_agent decides once, and names what it decided to ACP" do
    work = Path.join(System.tmp_dir!(), "coordinator work #{System.unique_integer([:positive])}")
    File.mkdir_p!(work)
    on_exit(fn -> File.rm_rf!(work) end)
    test = self()

    answer = fn %{prompt: [%{"text" => said}], named: named}, main ->
      send(test, {:prompt, named, said})
      send(main, {:update, self(), ACP.text("ok")})
    end

    io = %{elicit: fn _ -> true end, progress: fn _ -> :ok end, line: fn _ -> :ok end}

    Whittle.MCP.Agent.run(%{"task" => "zz wobble", "folder" => work}, io,
      sort: counted("plain"),
      answer: answer
    )

    assert_received {:prompt, "plain", "zz wobble"}
    once("zz wobble")
  end

  test "a check finds keys and bad JSON with code, and never changes the text" do
    assert Coordinator.check("def hello, do: :world", :secrets) == :ok

    assert {:warn, "It has what looks like a key or token in it."} =
             Coordinator.check("ghp_" <> String.duplicate("x", 30), :secrets)

    two = "AKIAABCDEFGHIJKLMNOP and -----BEGIN RSA PRIVATE KEY-----\nabc\n-----END RSA PRIVATE KEY-----"
    assert {:warn, "It has what look like 2 keys or tokens in it."} = Coordinator.check(two, :secrets)
    # Code that only names a key isn't one.
    assert Coordinator.check(~s[token = System.get_env("TOKEN")], :secrets) == :ok

    assert Coordinator.check(~s({"a": [1, 2]}), :json) == :ok
    assert {:error, "That isn't JSON."} = Coordinator.check("{a: 1}", :json)
  end

  test "what rules settled, with no model, reads as rules" do
    alias Whittle.Coordinator.Trail
    assert Trail.size("none") == "rules"
    assert Trail.size(nil) == "rules"
    assert Trail.size("tiny") == "tiny"
    assert Trail.summary([%{size: "none", model: "timezone", outcome: :passed, why: nil}]) == "rules timezone passed"
  end
end
