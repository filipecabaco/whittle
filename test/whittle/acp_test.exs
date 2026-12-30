defmodule Whittle.ACPTest do
  use ExUnit.Case
  alias Whittle.ACP
  alias Whittle.ACP.Answer

  setup do
    dir = Whittle.TestEnv.home("acp")
    Process.flag(:trap_exit, true)

    {:ok, dir: dir}
  end

  # A small model takes whatever's asked, unless it's sent to the large one.
  defp start(answer \\ fn _, _ -> :ok end) do
    test = self()
    ACP.new(fn line -> send(test, {:sent, JSON.decode!(line)}) end, answer, sort: fn _ -> "timezone" end)
  end

  defp say(s, m), do: ACP.handle({:line, JSON.encode!(Map.put(m, :jsonrpc, "2.0")) <> "\n"}, s)

  defp session(s, params \\ %{}) do
    s = say(s, %{id: 0, method: "initialize", params: %{protocolVersion: 2}})
    assert_receive {:sent, %{"id" => 0, "result" => %{"protocolVersion" => 1}}}
    s = say(s, %{id: "one", method: "session/new", params: Map.merge(%{cwd: "/tmp", mcpServers: []}, params)})
    assert_receive {:sent, %{"id" => "one", "result" => %{"sessionId" => id}}}
    assert_receive {:sent, %{"params" => %{"update" => %{"availableCommands" => [_ | _]}}}}
    {s, id}
  end

  defp prompt(s, id, text, n \\ 2),
    do: say(s, %{id: n, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: text}]}})

  # Takes in whatever the answer does, until it's over.
  defp settle(s) do
    receive do
      {kind, _, _} = m when kind in [:update, :ask, :pending, :given, :told] -> settle(ACP.handle(m, s))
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

  test "says once a session when a newer Whittle was installed since it started" do
    test = self()
    write = fn line -> send(test, {:sent, JSON.decode!(line)}) end
    s = ACP.new(write, fn _, _ -> :ok end, sort: fn _ -> "timezone" end, installed: fn -> "9.9.9" end)
    {s, id} = session(s)
    s = s |> prompt(id, "x") |> settle()
    assert_receive {:sent, %{"params" => %{"update" => %{"content" => %{"text" => "Whittle 9.9.9 is installed" <> _}}}}}
    assert_receive {:sent, %{"id" => 2, "result" => %{"stopReason" => "end_turn"}}}
    s |> prompt(id, "y", 3) |> settle()
    assert_receive {:sent, %{"id" => 3, "result" => _}}
    refute_received {:sent, %{"params" => %{"update" => %{"content" => %{"text" => "Whittle 9.9.9" <> _}}}}}

    # With none newer, nothing's said.
    {s, id} = session(start())
    s |> prompt(id, "x") |> settle()
    assert_receive {:sent, %{"id" => 2, "result" => _}}
    refute_received {:sent, %{"params" => %{"update" => %{"content" => %{"text" => "Whittle " <> _}}}}}
  end

  test "answers, and says when it broke" do
    {s, id} = session(start(fn %{cwd: "/tmp"}, main -> send(main, {:update, self(), ACP.text("café “hi”")}) end))
    s = s |> prompt(id, "x") |> settle()

    assert_receive {:sent,
                    %{
                      "method" => "session/update",
                      "params" => %{"sessionId" => ^id, "update" => %{"content" => %{"text" => "café “hi”"}}}
                    }}

    assert_receive {:sent, %{"id" => 2, "result" => %{"stopReason" => "end_turn"} = done}}
    refute is_map_key(done, "_meta")
    assert s.turns == %{}
    {s, id} = session(start(fn _, _ -> exit(:broke) end))
    s |> prompt(id, "x") |> settle()
    assert_receive {:sent, %{"params" => %{"update" => %{"content" => %{"text" => "Something went wrong."}}}}}
    assert_receive {:sent, %{"id" => 2, "result" => %{"stopReason" => "end_turn", "_meta" => %{"whittle/broke" => true}}}}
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
      s = prompt(s, id, "keep track of the time in tokyo")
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

  defp text(t), do: [%{"type" => "text", "text" => t}]

  test "it says only what it does" do
    start() |> say(%{id: 0, method: "initialize", params: %{protocolVersion: 1}})
    assert_receive {:sent, %{"id" => 0, "result" => %{"agentCapabilities" => caps}}}

    assert caps == %{
             "loadSession" => true,
             "mcpCapabilities" => %{"http" => true, "sse" => false},
             "promptCapabilities" => %{"image" => false, "audio" => false, "embeddedContext" => true},
             "sessionCapabilities" => %{"close" => %{}, "list" => %{}, "systemPrompt" => %{}, "additionalDirectories" => %{}}
           }
  end

  test "a linked file that was read reaches a small model, and the large model it escalates to" do
    alias Whittle.ACP.Attached
    link = %{"type" => "resource_link", "uri" => "file:///w/a.json", "name" => "a.json"}
    prompt = [link, %{"type" => "text", "text" => "how many"}]
    {words, files} = ACP.prompt(prompt)
    message = ACP.message(words, files)
    assert message == "how many\n\nAttached: file:///w/a.json"

    work = %{prompt: prompt, escalate: {:large, %{message: message}}, attached: %{links: ["file:///w/a.json"], given: %{}}}
    filled = Attached.fill(work, self(), fn "file:///w/a.json" -> "[1, 2]" end)

    assert [%{"type" => "resource", "resource" => %{"uri" => "file:///w/a.json", "text" => "[1, 2]"}}, _] = filled.prompt
    assert {:large, %{message: "how many\n\nAttached file:///w/a.json:\n```\n[1, 2]\n```"}} = filled.escalate

    # Nothing read, nothing changed.
    assert Attached.fill(work, self(), fn _ -> nil end) == work
    assert Attached.fill(%{prompt: prompt}, self()) == %{prompt: prompt}
  end

  test "which takes it" do
    s = %{sort: fn _ -> nil end}
    assert {:small, _, %{model: "timezone", source: :rule}} = ACP.route(text("what time is 3pm in tokyo in lisbon"), s)
    assert {:large, "refactor the parser", nil} = ACP.route(text("refactor the parser"), s)
    assert {:large, "explain", nil} = ACP.route(text("/large explain"), s)
    assert {:large, "explain", "qwen"} = ACP.route(text("/large:qwen explain"), s)
    assert {:large, "", "qwen"} = ACP.route(text("/large:qwen"), s)
    assert {:skill, "thing", "larger"} = ACP.route(text("/larger thing"), s)

    # Any other name is a skill's, or nobody's: a small model isn't asked by name.
    assert {:skill, "check the tests", "elixir:otp-thinking"} = ACP.route(text("/elixir:otp-thinking check the tests"), s)
    assert {:skill, "Use the demo skill.", "demo"} = ACP.route(text("/demo"), s)
    assert {:skill, "which are running", "docker"} = ACP.route(text("/docker which are running"), s)
    # A path isn't a name.
    assert {:large, "/etc/hosts refactor it", nil} = ACP.route(text("/etc/hosts refactor it"), s)
    assert {:small, "", nil} = ACP.route([], s)

    file = %{"type" => "resource", "resource" => %{"uri" => "file:///a.txt", "text" => "hi"}}
    assert {:large, "look\n\nAttached file:///a.txt:\n```\nhi\n```", nil} = ACP.route(text("look") ++ [file], s)
    json = %{"type" => "resource", "resource" => %{"uri" => "file:///a.json", "text" => "[1]"}}
    assert {:small, _, %{model: "jq"}} = ACP.route(text("how many") ++ [json], s)
    # A small model is asked only about what isn't plain.
    assert {:small, _, %{model: "mac", source: :sort}} =
             ACP.route(text("is my laptop nearly out of juice"), %{s | sort: fn _ -> "mac" end})
  end

  describe "the large model" do
    defp large(s), do: %{s | sort: fn _ -> nil end}

    test "answers as it writes, told what the app adds and what was said before" do
      Whittle.FakeLarge.start()
      guide = %{mode: "append", content: [%{type: "text", text: "Show UI with yaah."}, %{type: "text", text: "Be brief."}]}

      {s, id} =
        session(large(start(fn _, main -> send(main, {:update, self(), ACP.text("UTC 20:00")}) end)), %{systemPrompt: guide})

      s = s |> prompt(id, "what time is 12pm in san francisco in UTC") |> settle()
      s = s |> prompt(id, "refactor the parser", 3) |> settle()

      assert_receive {:sent,
                      %{"params" => %{"update" => %{"sessionUpdate" => "agent_message_chunk", "content" => %{"text" => "Hel"}}}}}

      assert_receive {:sent, %{"id" => 3, "result" => %{"stopReason" => "end_turn"}}}

      assert_received {:large,
                       %{
                         "stream" => true,
                         "messages" => [system, _, %{"content" => "UTC 20:00"}, %{"content" => "refactor the parser"}]
                       }}

      assert system["content"] =~ "You have no tools"
      assert system["content"] =~ "Show UI with yaah.\n\nBe brief."

      s |> prompt(id, "/large and the tests", 4) |> settle()

      assert_receive {:large,
                      %{
                        "messages" => [
                          _,
                          _,
                          _,
                          _,
                          %{"role" => "assistant", "content" => "Hello"},
                          %{"content" => "and the tests"}
                        ]
                      }}
    end

    test "is shown an image when it sees, and told there was one when it doesn't" do
      Whittle.FakeLarge.start()
      png = Base.encode64("a picture")
      image = %{type: "image", mimeType: "image/png", data: png}
      bad = [%{image | mimeType: "image/svg+xml"}, %{image | data: "https://evil.example/x.png"}]

      ask =
        &say(&1, %{id: &3, method: "session/prompt", params: %{sessionId: &2, prompt: [%{type: "text", text: &4}, image | bad]}})

      {s, id} = session(large(start()))
      s |> ask.(id, 2, "/large fix it") |> settle()

      assert_received {:large,
                       %{"messages" => [_, %{"content" => "fix it\n\n[An image came with this, and you can't see images." <> _}]}}

      stored = Whittle.Engine.stored()
      Whittle.Engine.store(put_in(stored, ["large", "big", "vision"], "/m/mmproj.gguf"))
      start() |> say(%{id: 0, method: "initialize", params: %{protocolVersion: 1}})
      assert_receive {:sent, %{"result" => %{"agentCapabilities" => %{"promptCapabilities" => %{"image" => true}}}}}

      # Asked plainly, it goes to the one that sees, not to a small model.
      {s, id} = session(start())
      s = s |> ask.(id, 3, "what's wrong with this") |> settle()
      url = "data:image/png;base64," <> png

      assert_received {:large,
                       %{
                         "messages" => [
                           _,
                           %{
                             "content" => [
                               %{"type" => "text", "text" => "what's wrong with this"},
                               %{"type" => "image_url", "image_url" => %{"url" => ^url}}
                             ]
                           }
                         ]
                       }}

      # Later turns have the image too, while the chat's open. On disk there are only the words.
      s = s |> prompt(id, "/large and now", 4) |> settle()

      assert_received {:large,
                       %{
                         "messages" => [
                           _,
                           %{"content" => [%{"text" => "what's wrong with this"}, %{"image_url" => %{"url" => ^url}}]},
                           _,
                           %{"content" => "and now"}
                         ]
                       }}

      kept = File.read!(Path.join([Whittle.Models.home(), "acp/sessions", id <> ".json"]))
      assert kept =~ "what's wrong with this"
      refute kept =~ png

      # A model that can't see is told there was one, and never sent it.
      Whittle.Engine.store(stored)
      s |> prompt(id, "/large still", 5) |> settle()
      assert_received {:large, %{"messages" => [_, %{"content" => "what's wrong with this\n\n[An image came" <> _} | _]}}
    end

    test "that isn't set says how to have one" do
      {s, id} = session(large(start()))
      s |> prompt(id, "refactor the parser") |> settle()

      assert_receive {:sent, %{"params" => %{"update" => %{"content" => %{"text" => text}}}}}
      assert text == "No small model here does that. To have a large model take the rest: whittle large add NAME mlx MODEL"
      assert_receive {:sent, %{"id" => 2, "result" => %{"stopReason" => "end_turn"}}}
    end

    test "stops writing when it's stopped" do
      Whittle.FakeLarge.start()
      {s, id} = session(large(start()))
      s = prompt(s, id, "refactor it, and wait")
      assert_receive {:large, _}, 2000
      s = say(s, %{method: "session/cancel", params: %{sessionId: id}})
      assert_receive {:sent, %{"id" => 2, "result" => %{"stopReason" => "cancelled"}}}
      assert s.turns == %{}
      assert_receive :gone, 2000
    end
  end

  describe "when the small model decided on can't answer" do
    @plain %{"name" => "plain", "kind" => "text", "size" => "tiny"}

    # It's decided on, and couldn't run. The large model only says what it was given.
    defp failing do
      test = self()

      large = fn work, main ->
        send(test, {:large_work, work})
        send(main, {:update, self(), ACP.text("big says")})
      end

      small = fn _, _, ctx ->
        send(test, {:task, ctx[:task]})
        {:error, "no port"}
      end

      ACP.new(fn line -> send(test, {:sent, JSON.decode!(line)}) end, &Answer.give/2,
        sort: fn _ -> "plain" end,
        large: large,
        coordinator: [find: fn _ -> {:ok, @plain} end, small: small, claim: fn _ -> nil end, learned: []]
      )
    end

    test "the large model answers, told what was tried, in one task that's finished with the turn" do
      {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:1/v1", model: "big")
      {s, id} = session(failing())
      s |> prompt(id, "zz wobble") |> settle()

      assert_received {:task, task} when is_reference(task)
      assert_received {:large_work, %{message: "zz wobble", task: ^task, system: system, tools: %{}}}
      assert system =~ "Tried: plain couldn't run: no port"
      assert_received {:sent, %{"params" => %{"update" => %{"content" => %{"text" => "big says"}}}}}
      assert_received {:sent, %{"id" => 2, "result" => %{"stopReason" => "end_turn"}}}
      # The turn's over, so its task is too.
      assert Whittle.Coordinator.trail(task) == []
    end

    test "without a large model, what went wrong is said" do
      {s, id} = session(failing())
      s |> prompt(id, "zz wobble") |> settle()

      refute_received {:large_work, _}
      assert_received {:sent, %{"params" => %{"update" => %{"content" => %{"text" => text}}}}}
      assert text =~ "plain couldn't answer it" and text =~ "no port"
      assert_received {:task, task}
      assert Whittle.Coordinator.trail(task) == []
    end
  end

  test "the app can only add words to the system prompt" do
    for {bad, why} <- [
          {%{mode: "override", content: [%{type: "text", text: "x"}]}, "only adds"},
          {%{mode: "append", content: [%{type: "image", data: "x", mimeType: "image/png"}]}, "Only text"},
          {%{mode: "append", content: []}, "nothing in it"}
        ] do
      s = say(start(), %{id: 0, method: "initialize", params: %{protocolVersion: 1}})
      say(s, %{id: 1, method: "session/new", params: %{cwd: "/tmp", mcpServers: [], systemPrompt: bad}})
      assert_receive {:sent, %{"id" => 1, "error" => %{"code" => -32602, "message" => message}}}
      assert message =~ why
    end
  end
end
