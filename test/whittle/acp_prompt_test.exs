defmodule Whittle.ACP.PromptTest do
  use ExUnit.Case
  alias Whittle.ACP
  alias Whittle.ACP.{Answer, Prompt, Sessions}

  @guide "# You are running inside yaah\n\nyaah is the desktop app showing this chat, and it renders real interface in it."
  @handoff """
  You're taking over this chat from Claude (personal). The conversation so far:

  User: what's the weather in lisbon?

  Agent: Sunny, 24°C.

  [tool] Fetch weather (completed)

  [switched to Whittle]\
  """

  setup do
    Whittle.TestEnv.home("acp prompt")
    Process.flag(:trap_exit, true)
    :ok
  end

  defp text(t), do: %{"type" => "text", "text" => t}
  defp link(path), do: %{"type" => "resource_link", "uri" => "file://" <> path, "name" => Path.basename(path)}
  defp brief, do: %{"type" => "resource", "resource" => %{"uri" => "file:///p/project.md", "text" => "# P\n\nA brief."}}

  # As yaah sends the first prompt after a switch: its guide, the brief, the hand-off, a file mentioned, what was typed.
  defp switched(request \\ "what time is it in sf?"),
    do: [text(@guide), brief(), text(@handoff), link("/p/notes.txt"), text(request)]

  describe "reading a prompt" do
    test "a hand-off: only what was typed is the request" do
      p = Prompt.split(switched())
      assert p.request == "what time is it in sf?"
      assert p.before == []
      assert p.handoff.from == "Claude (personal)"
      assert p.handoff.text =~ ~r/\AUser: what's the weather in lisbon\?/
      assert p.handoff.text =~ "[switched to Whittle]"
      assert p.instructions == [@guide]
      assert p.files == [{"file:///p/project.md", "# P\n\nA brief."}, {"file:///p/notes.txt", nil}]
      assert Prompt.earlier(p.handoff) =~ ~r/\AEarlier in this chat, with Claude \(personal\), before you took it over:\n\nUser: /
    end

    test "a hand-off with only files attached asks nothing" do
      p = Prompt.split([text(@handoff), link("/p/a.png")])
      assert {p.request, p.handoff.from} == {"", "Claude (personal)"}
    end

    test "an empty hand-off says nothing of what came before" do
      p = Prompt.split([text("You're taking over this chat from Codex. The conversation so far:\n\n(nothing yet)"), text("hi")])
      assert p.request == "hi"
      assert Prompt.earlier(p.handoff) == nil
    end

    test "a long hand-off keeps its latest" do
      old = String.duplicate("User: old\n\n", 3000)
      p = Prompt.split([text(@handoff <> "\n\n" <> old <> "User: newest"), text("x")])
      assert String.length(p.handoff.text) <= 12_001
      assert p.handoff.text =~ ~r/\A….*User: newest\z/s
    end

    test "several text blocks with nothing marked: the last is what's asked" do
      p = Prompt.split([text("Some notes from before."), text("And more."), text("which containers are running")])
      assert p.request == "which containers are running"
      assert p.before == ["Some notes from before.", "And more."]
      assert p.handoff == nil and p.instructions == []
      assert ACP.prompt([text("a"), text("b")]) == {"b", []}
    end

    test "text split by a file mentioned in it is one request, as an editor sends it" do
      p = Prompt.split([text("explain "), link("/p/parser.ex"), text(" in detail")])
      assert p.request == "explain  in detail"
      assert p.files == [{"file:///p/parser.ex", nil}]
      assert Prompt.split([text("explain"), link("/p/parser.ex"), text("please")]).request == "explain please"
    end

    test "one text block is the request, as ever" do
      assert %Prompt{request: "what time is it in tokyo", before: [], handoff: nil, instructions: []} =
               Prompt.split([text("  what time is it in tokyo ")])

      assert Prompt.split([]).request == ""
      assert Prompt.split(nil).request == ""
    end
  end

  describe "routing" do
    test "a hand-off and what time is it in sf? goes to timezone, with only the request" do
      s = %{sort: fn _ -> nil end}
      assert {:small, message, %{model: "timezone"}} = ACP.route(switched(), s)
      refute message =~ "taking over" or message =~ "lisbon" or message =~ "running inside yaah"
      assert message =~ ~r/\Awhat time is it in sf\?\n\nAttached/
    end

    test "unmarked text before the request isn't routed, but the large model is given it" do
      s = %{sort: fn _ -> nil end}
      assert {:small, _, %{model: "timezone"}} = ACP.route([text("refactor everything"), text("what time is it in sf?")], s)
      assert {:large, "notes\n\nrefactor the parser", nil} = ACP.route([text("notes"), text("refactor the parser")], s)
    end

    test "a long request reaches the large model whole, and only its start is decided on" do
      s = %{sort: fn _ -> nil end}
      long = "refactor this: " <> String.duplicate("line of code\n", 1_000) <> "and keep the tests"
      p = Prompt.split([text(long)])
      assert String.length(p.request) == 4_000
      assert p.request <> p.rest == long
      assert Prompt.words(p) == long
      assert {:large, ^long, nil} = ACP.route([text("/large " <> long)], s)
      assert {:large, ^long, nil} = ACP.route([text(long)], s)
    end
  end

  ## A session

  defp start(answer, opts \\ []) do
    test = self()
    ACP.new(fn line -> send(test, {:sent, JSON.decode!(line)}) end, answer, Keyword.merge([sort: fn _ -> nil end], opts))
  end

  defp say(s, m), do: ACP.handle({:line, JSON.encode!(Map.put(m, :jsonrpc, "2.0")) <> "\n"}, s)

  defp session(s) do
    s = say(s, %{id: 0, method: "initialize", params: %{protocolVersion: 1}})
    s = say(s, %{id: 1, method: "session/new", params: %{cwd: "/tmp", mcpServers: []}})
    assert_receive {:sent, %{"id" => 1, "result" => %{"sessionId" => id}}}
    {s, id}
  end

  defp prompt(s, id, blocks, n),
    do: say(s, %{id: n, method: "session/prompt", params: %{sessionId: id, prompt: blocks}})

  defp settle(s) do
    receive do
      {kind, _, _} = m when kind in [:update, :ask, :pending, :kept] -> settle(ACP.handle(m, s))
      {:EXIT, _, _} = m -> ACP.handle(m, s)
    after
      5000 -> flunk("never finished")
    end
  end

  defp said(n) do
    receive do
      {:sent, %{"id" => ^n, "result" => %{"stopReason" => _}}} ->
        []

      {:sent, %{"params" => %{"update" => %{"sessionUpdate" => "agent_message_chunk", "content" => %{"text" => t}}}}} ->
        [t | said(n)]

      {:sent, _} ->
        said(n)
    after
      2000 -> flunk("never ended")
    end
  end

  # The clock reads macOS's date -r.
  @tag :macos
  test "after a hand-off, timezone answers what was asked: the time in SF" do
    {s, id} = session(start(&Answer.give/2))
    s |> prompt(id, switched(), 2) |> settle()
    answer = Enum.join(said(2))
    assert answer =~ ~r/\*\*SF\*\*: \d\d:\d\d/
    refute answer =~ ~r/lisbon/i
  end

  test "the large model is told what was said before, all session long, and no small model is" do
    Whittle.FakeLarge.start()
    test = self()

    small = fn work, main ->
      send(test, {:small, work.prompt})
      Answer.give(work, main)
    end

    {s, id} = session(start(small))

    s = s |> prompt(id, switched("refactor the parser"), 2) |> settle()

    assert_receive {:large,
                    %{"messages" => [%{"role" => "system", "content" => system}, %{"role" => "user", "content" => asked}]}}

    assert system =~
             "Earlier in this chat, with Claude (personal), before you took it over:\n\nUser: what's the weather in lisbon?"

    assert system =~ "Agent: Sunny, 24°C."
    # yaah's guide is told it as the app's addition to the system prompt, as yaah sends it to agents that take one.
    assert system =~ "# You are running inside yaah"
    assert asked =~ ~r/\Arefactor the parser\n\nAttached/
    refute asked =~ "lisbon"
    refute_received {:small, _}

    # A later turn is still told, once, and the session's title is what was asked.
    s = s |> prompt(id, [text("and the tests")], 3) |> settle()
    assert_receive {:large, %{"messages" => [%{"content" => system} | rest]}}
    assert system =~ "User: what's the weather in lisbon?"
    assert length(String.split(system, "Earlier in this chat")) == 2
    refute Enum.any?(rest, &(&1["content"] =~ "lisbon"))
    assert s.sessions[id].title =~ ~r/\Arefactor the parser/

    # It's kept with the session, and there when it's opened again.
    assert {:ok, %{"earlier" => earlier}} = Sessions.load(id)
    assert earlier =~ "User: what's the weather in lisbon?"
  end

  test "a small model that can't answer hands the large model what was said before too" do
    test = self()

    large = fn work, main ->
      send(test, {:large_work, work})
      send(main, {:update, self(), ACP.text("big")})
    end

    small = fn _, _, _ -> {:error, "no port"} end
    plain = %{"name" => "plain", "kind" => "text", "size" => "tiny"}

    s =
      start(&Answer.give/2,
        sort: fn _ -> "plain" end,
        large: large,
        coordinator: [find: fn _ -> {:ok, plain} end, small: small, claim: fn _ -> nil end, learned: []]
      )

    {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:1/v1", model: "big")
    {s, id} = session(s)
    s |> prompt(id, [text(@handoff), text("zz wobble")], 2) |> settle()
    assert_received {:large_work, %{message: "zz wobble", earlier: earlier, system: system}}
    assert earlier =~ "User: what's the weather in lisbon?"
    assert system =~ "Tried: plain couldn't run: no port"
  end

  @tag :macos
  test "a command about an attached file is tried on it before it's given" do
    test = self()

    small = fn _, _, _ -> {:ok, "jq -rs 'map(.name)' plants.jsonl", %{size: "tiny", verified: false}} end
    shell = %{"name" => "shell-helper", "kind" => "command", "size" => "tiny"}

    s =
      start(&Answer.give/2,
        sort: fn _ -> "shell-helper" end,
        large: fn _, _ -> send(test, :large) end,
        coordinator: [find: fn _ -> {:ok, shell} end, small: small, claim: fn _ -> nil end, learned: []]
      )

    {s, id} = session(s)
    plants = %{"uri" => "file:///p/plants.jsonl", "text" => ~s({"name":"Fern"}\n{"name":"Moss"}\n)}
    asked = "zz wobble the names, one per line, as plain text"
    s |> prompt(id, [%{"type" => "resource", "resource" => plants}, text(asked)], 2) |> settle()
    assert 2 |> said() |> Enum.join() =~ "jq -rs 'map(.name) | .[]' plants.jsonl"
    refute_received :large
  end
end
