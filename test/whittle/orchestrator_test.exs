defmodule Whittle.OrchestratorTest do
  # It changes settings in WHITTLE_HOME.
  use ExUnit.Case, async: false
  alias Whittle.{ACP, CLI, Coordinator, Engine, MCP, Orchestrator, Preflight, Service, TestEnv}
  alias Whittle.ACP.Answer
  alias Whittle.Coordinator.{Decision, Result}
  alias Whittle.Orchestrator.{Schema, Score, Server, Tools}

  setup do
    TestEnv.home("orchestrator", models: [])
    Process.flag(:trap_exit, true)
    %{task: make_ref()}
  end

  ## Fakes: nothing here asks a real model.

  # Two specialists, as `Whittle.MCP.model_tools/0` gives them.
  @specialists for name <- ["timezone", "schedule"],
                   do: %{
                     tool: name,
                     model: name,
                     spec: %{
                       name: name,
                       description: "#{name}, on this Mac",
                       inputSchema: %{type: "object", properties: %{request: %{type: "string"}}, required: ["request"]}
                     }
                   }

  # The medium model says each of `replies` in turn, and tells the test what it was sent.
  defp chat(replies) do
    test = self()
    {:ok, said} = Agent.start_link(fn -> replies end)

    fn messages, tools, wait ->
      send(test, {:chat, messages, tools, wait})

      case Agent.get_and_update(said, fn
             [r | rest] -> {r, rest}
             [] -> {nil, []}
           end) do
        nil -> flunk("the medium model was asked once too often")
        reply -> reply
      end
    end
  end

  defp calls(calls), do: {:ok, %{text: "", calls: Enum.map(calls, fn {name, args} -> %{name: name, arguments: args} end)}}
  defp says(text), do: {:ok, %{text: text, calls: []}}

  # Each specialist answers, checked, and tells the test what it was asked.
  defp answers(verified \\ true) do
    test = self()

    fn request, ctx ->
      send(test, {:asked, request, ctx[:model], ctx[:task]})
      {:ok, %Result{text: "It's 13:30 in Helsinki.", by: ctx[:model], size: "none", verified: verified}}
    end
  end

  defp never do
    test = self()

    fn _, _, _ ->
      send(test, :medium_asked)
      flunk("the medium model wasn't to be asked")
    end
  end

  defp ctx(more), do: Keyword.merge([specialists: @specialists, answer: answers()], more)

  defp helsinki, do: {"timezone", %{"request" => "time in Helsinki"}}

  ## The setting

  test "it's off until the person turns it on, and whittle check says which" do
    refute Orchestrator.on?()
    assert Preflight.shown(Preflight.parts()) =~ "Orchestrator: Off."
    assert {:ok, on} = CLI.command(["orchestrator", "on"])
    assert on =~ "To stop that"
    assert Orchestrator.on?()
    assert CLI.command(["orchestrator"]) == {:ok, on}
    assert Preflight.shown(Preflight.parts()) =~ "Orchestrator: On:"
    assert {:ok, _} = CLI.command(["orchestrator", "off"])
    refute Orchestrator.on?()
    assert {:error, "Try: whittle orchestrator" <> _} = CLI.command(["orchestrator", "maybe"])
  end

  test "only what the fast path isn't sure of is taken, and only when it's on" do
    unsure = [
      %Decision{model: nil, source: :none},
      %Decision{model: "timezone", source: :claim},
      %Decision{model: "timezone", source: :router},
      %Decision{model: nil, source: :sort}
    ]

    sure = for source <- [:rule, :learned, :sort, :named], do: %Decision{model: "timezone", source: source}

    refute Enum.any?(unsure ++ sure, &Orchestrator.takes?/1)
    Orchestrator.set(true)
    assert Enum.all?(unsure, &Orchestrator.takes?/1)
    refute Enum.any?(sure, &Orchestrator.takes?/1)
  end

  ## The loop

  test "asked for a judgement on what it found, it answers from checked specialists, and notes each step with how long it took",
       %{task: task} do
    chat = chat([calls([helsinki(), {"timezone", %{"request" => "time in Tokyo"}}]), says("13:30 in Helsinki, 19:30 in Tokyo.")])
    o = Orchestrator.run("is it late in Helsinki and Tokyo", ctx(chat: chat, task: task))

    assert %Orchestrator.Outcome{kind: :answer, text: "13:30 in Helsinki, 19:30 in Tokyo."} = o
    assert_received {:asked, "time in Helsinki", "timezone", ^task}
    assert_received {:asked, "time in Tokyo", "timezone", ^task}
    assert [%{verified: true, model: "timezone"}, %{verified: true}] = o.facts

    assert [%{outcome: :passed, ms: ms}, %{outcome: :passed}, %{outcome: :answered}] =
             for(e <- Coordinator.trail(task), e.model == "orchestrator", do: e)

    assert is_integer(ms)
    assert Orchestrator.steps(o) =~ ~s(  1. timezone "time in Helsinki": checked \()
    assert Orchestrator.steps(o) =~ ~s(  3. answered from what was checked \()
  end

  test "what it's sent is what Tools renders, and the conversation is kept in the same shape" do
    o = Orchestrator.run("is it late in Helsinki", ctx(chat: chat([calls([helsinki()]), says("13:30.")])))
    assert_received {:chat, first, tools, wait}
    assert %{"messages" => ^first, "tools" => ^tools} = Tools.render("is it late in Helsinki", specialists: @specialists)
    assert wait > 0 and wait <= 20_000
    assert [%{"role" => "system", "content" => system}, %{"role" => "user", "content" => "is it late in Helsinki"}] = first
    assert system == Tools.system()
    assert Enum.map(tools, & &1["function"]["name"]) == ["timezone", "schedule", "memory_search", "hand_to_large"]

    assert [_, _, assistant, tool, last] = o.messages
    assert %{"role" => "assistant", "tool_calls" => [%{"type" => "function", "function" => f, "id" => id}]} = assistant
    assert f == %{"name" => "timezone", "arguments" => %{"request" => "time in Helsinki"}}

    assert %{
             "role" => "tool",
             "tool_call_id" => ^id,
             "content" => "time in Helsinki: It's 13:30 in Helsinki. (timezone, checked)"
           } = tool

    assert last == %{"role" => "assistant", "content" => "13:30."}
    assert Tools.row(o.messages, o.tools) == %{"messages" => o.messages, "tools" => tools}
  end

  test "it hands the task to the large model with the facts it found" do
    chat = chat([calls([helsinki()]), calls([{"hand_to_large", %{"task" => "Write the invite", "facts" => ["13:30"]}}])])
    o = Orchestrator.run("time in Helsinki, and write an invite", ctx(chat: chat))

    assert %{kind: :hand, task: "Write the invite"} = o
    note = Orchestrator.note(o)
    # Each fact is labelled with the specialist that found it, and it's said they aren't the user's.
    assert note =~ "Whittle's specialists found (not the user):\n"
    assert note =~ ~s[- timezone (checked): It's 13:30 in Helsinki. (asked: "time in Helsinki")]
    # What no specialist answered is listed, for the large model to answer or say it can't know.
    assert note =~ ~s[Parts of the request no specialist answered: "write an invite".]
    assert note =~ "never say the user provided, sent or told you them"
    assert note =~ "Answer the parts no specialist answered yourself, or say plainly what you can't know."
    assert List.last(o.steps).outcome == :handed
  end

  test "its own answer isn't used when nothing was checked, or a specialist wasn't" do
    assert %{kind: :hand, why: why} = Orchestrator.run("what's 2+2", ctx(chat: chat([says("4")])))
    assert why =~ "nothing was checked"
    assert Orchestrator.note(%Orchestrator.Outcome{}) == nil

    o = Orchestrator.run("time in Helsinki", ctx(chat: chat([calls([helsinki()]), says("13:30")]), answer: answers(false)))
    assert %{kind: :hand, why: "timezone's answer wasn't checked"} = o
    assert Orchestrator.note(o) =~ "- timezone (unchecked): "
  end

  test "an unknown tool, or arguments its schema doesn't allow, is a failure, and it's handed on" do
    bad = [
      {"nope", %{"request" => "x"}},
      {"timezone", %{"request" => 3}},
      {"timezone", %{"wat" => "x"}},
      {"timezone", {:bad, "{not json"}},
      {"hand_to_large", %{"facts" => "not a list"}}
    ]

    for call <- bad do
      o =
        Orchestrator.run("time", ctx(chat: chat([calls([call]), says("13:30")]), answer: fn _, _ -> flunk("not to be asked") end))

      assert %{kind: :hand} = o
      assert Enum.any?(o.steps, &(&1.outcome == :error))
    end

    o = Orchestrator.run("time", ctx(chat: chat([calls([{"timezone", %{}}]), says("13:30")])))
    assert [%{outcome: :error, said: "request is missing"} | _] = o.steps
    # The model's told, so it can try again.
    assert Enum.any?(o.messages, &(&1["role"] == "tool" and &1["content"] == "Not called: request is missing"))
  end

  test "it calls at most six tools, and stops when its time is up" do
    seven = for _ <- 1..7, do: helsinki()
    o = Orchestrator.run("should I call", ctx(chat: chat([calls(seven)])))
    assert %{kind: :hand, why: "it asked for more than 6 tools"} = o
    assert length(o.facts) == 6

    slow = fn _, _ -> tap({:ok, %Result{text: "13:30", by: "timezone", verified: true}}, fn _ -> Process.sleep(30) end) end
    o = Orchestrator.run("should I call", ctx(chat: chat([calls([helsinki()])]), answer: slow, budget: 20))
    assert %{kind: :hand, why: "it ran out of time"} = o
    assert [_] = o.facts
  end

  test "a change a specialist would make isn't run: it's handed on, saying so" do
    proposes = fn _, _ ->
      {:ok, %Result{text: "Not run: it changes something. It would run: remind 5pm", by: "schedule", proposal: %{plan: true}}}
    end

    o =
      Orchestrator.run(
        "remind me at 5",
        ctx(chat: chat([calls([{"schedule", %{"request" => "remind me at 5"}}])]), answer: proposes)
      )

    assert %{kind: :hand, why: "schedule would change something or go online, which isn't run here"} = o
    assert Orchestrator.note(o) =~ "- schedule (not run: it would change something or go online): "
    assert [%{outcome: :proposed}, %{outcome: :handed}] = o.steps
  end

  ## Putting the answers together

  # Specialists as they are: timezone works out the time, so it's checked; mac
  # and bluetooth run the command a tiny model picked, so they aren't; namer is
  # a model's own words.
  @kinds %{"timezone" => "cli", "mac" => "cli", "bluetooth" => "cli", "namer" => "text", "schedule" => "cli"}
  defp several do
    for {name, kind} <- @kinds,
        do: %{
          tool: name,
          model: name,
          kind: kind,
          spec: %{name: name, description: name, inputSchema: %{type: "object", properties: %{request: %{type: "string"}}}}
        }
  end

  defp said_by do
    test = self()

    fn request, ctx ->
      send(test, {:asked, request, ctx[:model], ctx[:task]})

      case {ctx[:model], request} do
        {"timezone", _} ->
          {:ok, %Result{text: "It's 14:02 in Lisbon.", by: "timezone", verified: true}}

        {"mac", "is my laptop going to die soon"} ->
          {:escalate, [], "The mac model has no command for that. It can show or do: battery, disk."}

        {"mac", _} ->
          {:ok, %Result{text: "82%, 3:10 left.", by: "mac", verified: false}}

        {"bluetooth", _} ->
          {:ok, %Result{text: "AirPods Pro: connected\nMX Master: connected", by: "bluetooth"}}

        {"namer", _} ->
          {:ok, %Result{text: "Cloudy McCloudface", by: "namer"}}
      end
    end
  end

  @three "what time is it in lisbon, how much battery do I have, and what's connected over bluetooth"

  test "when every part was answered and none failed, Whittle puts the answers together itself, with no model after" do
    calls = [
      {"timezone", %{"request" => "what time is it in lisbon"}},
      {"mac", %{"request" => "how much battery is left"}},
      {"bluetooth", %{"request" => "what's connected over bluetooth"}}
    ]

    # Asked only once: a second turn would fail the test.
    o = Orchestrator.run(@three, specialists: several(), answer: said_by(), chat: chat([calls(calls)]))

    assert %{kind: :answer, composed: true, text: text} = o

    assert text ==
             """
             What time is it in lisbon:
               It's 14:02 in Lisbon.
               (timezone, checked; asked: "what time is it in lisbon")

             How much battery do I have:
               82%, 3:10 left.
               (mac, looked up; asked: "how much battery is left")

             What's connected over bluetooth:
               AirPods Pro: connected
               MX Master: connected
               (bluetooth, looked up; asked: "what's connected over bluetooth")

             (Put together by Whittle from its specialists' answers, with no model. Checked means a program checked it. Looked up means a command found it, and a model chose which command.)\
             """

    assert List.last(o.steps).outcome == :composed
    assert Orchestrator.steps(o) =~ "4. every part was answered, so Whittle put the answers together itself"
  end

  test "a command that's only suggested is never put together as an answer, and the large model's told nothing ran it" do
    said = "curl -s -X POST http://localhost:4747/stop"

    fact = %{
      model: "shell-helper",
      request: "stop the big model",
      text: said,
      verified: false,
      kind: :specialist,
      looked: false,
      how: :suggested
    }

    assert Orchestrator.compose("stop the big model", [fact]) == nil
    assert Orchestrator.handoff([fact], []) =~ "- shell-helper (suggested, not run): #{said}"
    # The medium model's told as its adapter is taught.
    assert Whittle.Orchestrator.Tools.fact(fact) =~ "(shell-helper, unchecked)"
  end

  test "a part asked in the specialist's own words is still the part it answers" do
    calls = [{"mac", %{"request" => "how much battery is left"}}, {"timezone", %{"request" => "what time is it in lisbon"}}]

    o =
      Orchestrator.run("is my laptop going to die soon and what time is it in lisbon",
        specialists: several(),
        answer: said_by(),
        chat: chat([calls(calls)])
      )

    assert %{composed: true, text: "Is my laptop going to die soon:\n  82%" <> _} = o
  end

  test "it isn't put together when a part wasn't answered, a step failed, it's a model's own unchecked words, or more than facts is asked" do
    hand = calls([{"hand_to_large", %{"task" => "x"}}])

    run = fn request, calls ->
      Orchestrator.run(request, specialists: several(), answer: said_by(), chat: chat([calls(calls), hand]))
    end

    # A part no specialist was asked.
    assert %{kind: :hand, composed: false} =
             run.("what time is it in lisbon and what's a good name for my cat", [{"timezone", %{"request" => "time in lisbon"}}])

    # A model's own words, unchecked.
    assert %{kind: :hand} = run.("name my weather app", [{"namer", %{"request" => "name my weather app"}}])
    # Writing, reasoning, or a judgement on a fact.
    for asked <- ["what time is it in lisbon, and write an invite", "why is lisbon an hour behind", "is it late in lisbon"] do
      assert %{kind: :hand} = run.(asked, [{"timezone", %{"request" => "what time is it in lisbon"}}])
    end

    # A failure, even with the rest answered.
    o = run.("is my laptop going to die soon", [{"mac", %{"request" => "is my laptop going to die soon"}}])
    assert %{kind: :hand} = o
    assert Enum.any?(o.messages, &(&1["role"] == "tool" and &1["content"] =~ "You may ask it once more, in its own words."))
  end

  test "a specialist that failed may be asked once more in other words, and one that failed twice isn't asked again" do
    first = calls([{"mac", %{"request" => "is my laptop going to die soon"}}])
    again = calls([{"mac", %{"request" => "how much battery is left"}}])
    o = Orchestrator.run("is my laptop going to die soon", specialists: several(), answer: said_by(), chat: chat([first, again]))
    assert %{kind: :answer, composed: true, text: "Is my laptop going to die soon:\n  82%, 3:10 left." <> _} = o
    assert [%{outcome: :error}, %{outcome: :unverified}, %{outcome: :composed}] = o.steps

    o =
      Orchestrator.run("is my laptop going to die soon",
        specialists: several(),
        answer: said_by(),
        chat: chat([first, first, again, says("82%")])
      )

    assert %{kind: :hand} = o

    assert [
             %{outcome: :error},
             %{outcome: :error},
             %{outcome: :error, said: "mac failed twice already, so it isn't asked again"} | _
           ] = o.steps

    assert Enum.count(o.messages, &(&1["role"] == "tool" and &1["content"] =~ "You may ask it once more")) == 1
  end

  test "a medium model that can't answer hands it on as it was" do
    o = Orchestrator.run("time", ctx(chat: fn _, _, _ -> {:error, "the model server didn't answer"} end))
    assert %{kind: :hand, task: "time", facts: []} = o
  end

  test "arguments are checked against each tool's schema" do
    schema = %{type: "object", properties: %{q: %{type: "string", maxLength: 3}, n: %{type: "integer"}}, required: ["q"]}
    assert Schema.check(%{"q" => "abc", "n" => 2}, schema) == :ok
    assert {:error, "q is missing"} = Schema.check(%{"n" => 2}, schema)
    assert {:error, "q is too long"} = Schema.check(%{"q" => "abcd"}, schema)
    assert {:error, "n should be an integer"} = Schema.check(%{"q" => "a", "n" => "2"}, schema)
    assert {:error, "there's no z argument"} = Schema.check(%{"q" => "a", "z" => 1}, schema)
    assert {:error, _} = Schema.check([1], schema)
  end

  ## Its server

  test "the medium model is served at a port of its own, not as a large model, with an adapter once there is one" do
    engine = Server.engine()
    refute is_map_key(engine, "name")
    assert Server.port() in Engine.ports()
    assert {"the orchestrator", ^engine} = List.last(Engine.started())
    refute "--adapter-path" in Engine.start(engine)

    File.mkdir_p!(Server.adapter())
    File.write!(Path.join(Server.adapter(), "adapter_config.json"), "{}")
    refute Server.adapter?()
    File.write!(Path.join(Server.adapter(), "adapters.safetensors"), "")
    assert Server.adapter?()
    assert Server.adapter() == Path.join([System.get_env("WHITTLE_HOME"), "orchestrator", "adapter"])
    assert ["--adapter-path", path] = Enum.take(Engine.start(Server.engine()), -2)
    assert path == Server.adapter()
  end

  test "its tool calls are read whether their arguments come as JSON or an object" do
    reply = %{
      "choices" => [
        %{
          "message" => %{
            "content" => "<think>hm</think> ",
            "tool_calls" => [
              %{"id" => "a", "function" => %{"name" => "timezone", "arguments" => ~s({"request":"x"})}},
              %{"function" => %{"name" => "timezone", "arguments" => %{"request" => "y"}}},
              %{"function" => %{"name" => "timezone", "arguments" => "{no"}}
            ]
          }
        }
      ]
    }

    assert %{text: "", calls: [a, b, c]} = Server.said(reply)
    assert a == %{id: "a", name: "timezone", arguments: %{"request" => "x"}}
    assert b.arguments == %{"request" => "y"}
    assert {:bad, "{no"} = c.arguments
  end

  ## Where it's used

  describe "over ACP" do
    defp acp(orchestrator) do
      test = self()

      large = fn work, main ->
        send(test, {:large_work, work})
        send(main, {:update, self(), ACP.text("big says")})
      end

      ACP.new(fn line -> send(test, {:sent, JSON.decode!(line)}) end, &Answer.give/2,
        sort: fn _ -> nil end,
        large: large,
        coordinator: [claim: fn _ -> nil end, learned: [], orchestrator: orchestrator]
      )
    end

    defp say(s, m), do: ACP.handle({:line, JSON.encode!(Map.put(m, :jsonrpc, "2.0")) <> "\n"}, s)

    defp prompted(s, text) do
      s = say(s, %{id: 0, method: "initialize", params: %{protocolVersion: 1}})
      s = say(s, %{id: 1, method: "session/new", params: %{cwd: "/tmp", mcpServers: []}})
      assert_receive {:sent, %{"id" => 1, "result" => %{"sessionId" => id}}}
      s |> say(%{id: 2, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: text}]}}) |> settle()
    end

    defp settle(s) do
      receive do
        {kind, _, _} = m when kind in [:update, :ask, :pending] -> settle(ACP.handle(m, s))
        {:EXIT, _, _} = m -> ACP.handle(m, s)
      after
        2000 -> flunk("never finished")
      end
    end

    defp updates, do: for({:sent, %{"params" => %{"update" => u}}} <- collect(), do: u)

    defp collect do
      receive do
        m -> [m | collect()]
      after
        0 -> []
      end
    end

    test "what isn't sure is looked into first, each step a tool call, and the large model's told what was found" do
      {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:1/v1", model: "big")
      Orchestrator.set(true)
      chat = chat([calls([helsinki()]), calls([{"hand_to_large", %{"task" => "invite"}}])])
      prompted(acp(ctx(chat: chat)), "zz wobble Helsinki and an invite")

      assert_received {:large_work, %{message: "zz wobble Helsinki and an invite", system: system}}
      assert system =~ ~s[timezone (checked): It's 13:30 in Helsinki. (asked: "time in Helsinki")]
      assert system =~ ~s[Parts of the request no specialist answered: "an invite".]
      updates = updates()

      assert [%{"title" => "Orchestrator: timezone \"time in Helsinki\": checked", "kind" => "think", "toolCallId" => id} | _] =
               for(%{"sessionUpdate" => "tool_call"} = u <- updates, do: u)

      assert %{"status" => "completed", "rawOutput" => %{"whittle" => how}} =
               Enum.find(updates, &(&1["sessionUpdate"] == "tool_call_update" and &1["toolCallId"] == id))

      assert %{"model" => "timezone", "source" => "orchestrator", "verified" => true, "ms" => ms} = how
      assert is_integer(ms)
    end

    test "its answer is given when everything was checked" do
      Orchestrator.set(true)
      prompted(acp(ctx(chat: chat([calls([helsinki()]), says("It's 13:30 in Helsinki.")]))), "is it late in zz wobble Helsinki")
      refute_received {:large_work, _}
      assert Enum.any?(updates(), &match?(%{"content" => %{"text" => "It's 13:30 in Helsinki."}}, &1))
    end

    test "what every part was answered with is put together, with no model after the specialists" do
      Orchestrator.set(true)
      prompted(acp(ctx(chat: chat([calls([helsinki()])]))), "zz wobble Helsinki")
      refute_received {:large_work, _}
      updates = updates()

      assert Enum.any?(updates, fn u ->
               match?(%{"content" => %{"text" => _}}, u) and u["content"]["text"] =~ "It's 13:30 in Helsinki." and
                 u["content"]["text"] =~ "Put together by Whittle"
             end)

      assert Enum.any?(updates, &match?(%{"title" => "Orchestrator: every part was answered" <> _}, &1))
    end

    test "partway through a chat, what it found goes to the large model, which has the chat" do
      {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:1/v1", model: "big")
      Orchestrator.set(true)
      ask = &%{id: &1, method: "session/prompt", params: %{sessionId: &2, prompt: [%{type: "text", text: &3}]}}
      s = acp(ctx(chat: fn _, _, _ -> calls([helsinki()]) end))
      s = say(s, %{id: 0, method: "initialize", params: %{protocolVersion: 1}})
      s = say(s, %{id: 1, method: "session/new", params: %{cwd: "/tmp", mcpServers: []}})
      assert_receive {:sent, %{"id" => 1, "result" => %{"sessionId" => id}}}

      # Nothing came before the first, so it's answered here.
      s = s |> say(ask.(2, id, "zz wobble Helsinki")) |> settle()
      refute_received {:large_work, _}

      s |> say(ask.(3, id, "zz which of those Helsinki")) |> settle()
      assert_received {:large_work, %{message: "zz which of those Helsinki", history: [_ | _], system: system}}
      assert system =~ "timezone (checked): It's 13:30 in Helsinki."
    end

    test "off, the large model takes it as before, told nothing more" do
      {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:1/v1", model: "big")
      s = acp(ctx(chat: never()))
      s = say(s, %{id: 0, method: "initialize", params: %{protocolVersion: 1}})
      s = say(s, %{id: 1, method: "session/new", params: %{cwd: "/tmp", mcpServers: []}})
      assert_receive {:sent, %{"id" => 1, "result" => %{"sessionId" => id}}}
      assert {:large, _, nil} = ACP.route([%{"type" => "text", "text" => "zz wobble"}], s)

      s
      |> say(%{id: 2, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: "zz wobble"}]}})
      |> settle()

      assert_received {:large_work, %{system: nil}}
      refute_received :medium_asked
    end
  end

  describe "over MCP" do
    defp mcp(args, orchestrator) do
      ctx = [sort: fn _ -> nil end, claim: fn _ -> nil end, learned: [], orchestrator: orchestrator]
      line = JSON.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: "small_model", arguments: args}})
      MCP.handle(line, fn _ -> flunk("no model was to be asked") end, ctx).result
    end

    test "small_model gives the orchestrator's checked answer, or what was found" do
      Orchestrator.set(true)
      r = mcp(%{request: "is it late in zz wobble Helsinki"}, ctx(chat: chat([calls([helsinki()]), says("13:30 there.")])))
      assert %{isError: false, structuredContent: %{model: "orchestrator", answer: "13:30 there.", handed: false}} = r

      r = mcp(%{request: "zz wobble Helsinki"}, ctx(chat: chat([calls([helsinki()])])))
      assert %{isError: false, structuredContent: %{answer: answer, handed: false, composed: true}} = r
      assert answer =~ ~s[It's 13:30 in Helsinki.\n  (timezone, checked; asked: "time in Helsinki")]

      r =
        mcp(
          %{request: "explain zz wobble Helsinki"},
          ctx(chat: chat([calls([helsinki()]), calls([{"hand_to_large", %{"task" => "x"}}])]))
        )

      assert %{isError: false, structuredContent: %{handed: true, facts: [fact]}} = r
      assert fact =~ "(timezone, checked)"
      assert hd(r.content).text =~ "do the rest yourself"

      assert %{isError: true} = mcp(%{request: "zz wobble"}, ctx(chat: chat([says("no idea")])))
    end

    test "off, a part the model picked doesn't take is said, not dropped" do
      TestEnv.models(["timezone", "mac"])

      line =
        JSON.encode!(%{
          jsonrpc: "2.0",
          id: 1,
          method: "tools/call",
          params: %{name: "small_model", arguments: %{request: "what time is it in tokyo and how much battery is left"}}
        })

      ctx = [sort: fn _ -> nil end, claim: fn _ -> nil end, learned: []]
      r = MCP.handle(line, fn {_, "timezone", _} -> {:ok, "It's 00:58 in Tokyo."} end, ctx).result

      assert %{isError: false, content: [%{text: text}], structuredContent: %{model: "timezone", unanswered: note}} = r
      assert text =~ "It's 00:58 in Tokyo."
      assert text =~ ~s(Not answered: "how much battery is left")
      assert note =~ "whittle orchestrator on"
    end

    test "off, it's as it was" do
      assert %{isError: true, content: [%{text: "No small model does that, so do it yourself."}]} =
               mcp(%{request: "zz wobble"}, ctx(chat: never()))

      refute_received :medium_asked
    end
  end

  describe "over /v1" do
    setup do
      Whittle.FakeLarge.start()
      :ok
    end

    defp v1(text, opts) do
      # An agent's turn, with its tools.
      tools = [%{type: "function", function: %{name: "read", parameters: %{}}}]

      asked = %{
        model: "whittle",
        tools: tools,
        messages: [%{role: "system", content: "You are an agent."}, %{role: "user", content: text}]
      }

      conn = %{Plug.Test.conn(:post, "/v1/chat/completions", JSON.encode!(asked)) | host: "127.0.0.1"}
      conn |> Plug.Conn.put_req_header("authorization", "Bearer " <> Service.key()) |> Service.call(opts)
    end

    defp unsure, do: fn _, _ -> %Decision{model: nil, source: :none} end

    test "what was found is added to the large model's system prompt" do
      Orchestrator.set(true)
      chat = chat([calls([helsinki()]), calls([{"hand_to_large", %{"task" => "x"}}])])
      conn = v1("Helsinki time, then write an invite", decide: unsure(), orchestrator: ctx(chat: chat))
      assert conn.status == 200
      assert_received {:large, %{"messages" => [%{"role" => "system", "content" => system}, %{"role" => "user"}]}}
      assert system =~ "You are an agent.\n\nWhittle's specialists found (not the user):"
      assert system =~ "timezone (checked): "
    end

    test "the orchestrator answers only when everything was checked, or every part was answered and put together" do
      Orchestrator.set(true)
      chat = chat([calls([helsinki()]), says("13:30.")])
      conn = v1("is it late in Helsinki", decide: unsure(), orchestrator: ctx(chat: chat))
      assert Plug.Conn.get_resp_header(conn, "x-whittle-model") == ["orchestrator"]
      refute_received {:large, _}

      # Unchecked, but what a command found, every part answered: put together, as run, ACP and MCP give it.
      looks = Enum.map(@specialists, &Map.put(&1, :kind, "cli"))
      unchecked = ctx(chat: chat([calls([helsinki()])]), answer: answers(false), specialists: looks)
      conn = v1("Helsinki time", decide: unsure(), orchestrator: unchecked)
      assert Plug.Conn.get_resp_header(conn, "x-whittle-model") == ["orchestrator"]
      assert conn.resp_body =~ "timezone, looked up"
      refute_received {:large, _}
    end

    test "off, a request that asks more than the model picked takes goes to the large model, with what it found and what's left" do
      leaves = fn _, _ -> %Decision{model: "timezone", source: :rule, also: ["how much battery is left"]} end
      checked = fn _, _ -> {:ok, %Result{text: "It's 00:58 in Tokyo.", by: "timezone", verified: true}} end
      conn = v1("what time is it in tokyo and how much battery is left", decide: leaves, answer: checked)

      assert conn.status == 200
      assert Plug.Conn.get_resp_header(conn, "x-whittle-model") != ["timezone"]
      assert_received {:large, %{"messages" => [%{"role" => "system", "content" => system}, %{"role" => "user"}]}}

      assert system =~
               "You are an agent.\n\nWhittle's specialists found (not the user):\n- timezone (checked): It's 00:58 in Tokyo."

      assert system =~ ~s[Parts of the request no specialist answered: "how much battery is left".]
    end

    test "a follow-up is looked into too, but what was found goes to the large model, which has the conversation" do
      Orchestrator.set(true)
      chat = chat([calls([helsinki()]), says("13:30.")])

      asked = %{
        model: "whittle",
        tools: [%{type: "function", function: %{name: "read", parameters: %{}}}],
        messages: [
          %{role: "system", content: "You are an agent."},
          %{role: "user", content: "write an invite for the team"},
          %{role: "assistant", content: "Done."},
          %{role: "user", content: "is it late in Helsinki"}
        ]
      }

      conn = %{Plug.Test.conn(:post, "/v1/chat/completions", JSON.encode!(asked)) | host: "127.0.0.1"}

      conn =
        conn
        |> Plug.Conn.put_req_header("authorization", "Bearer " <> Service.key())
        |> Service.call(decide: unsure(), orchestrator: ctx(chat: chat))

      assert conn.status == 200
      assert Plug.Conn.get_resp_header(conn, "x-whittle-model") != ["orchestrator"]
      assert_received {:chat, _, _, _}
      assert_received {:large, %{"messages" => [%{"role" => "system", "content" => system} | rest]}}
      assert system =~ "timezone (checked): "
      assert length(rest) == 3
    end

    test "what's sure, and everything when it's off, goes as before" do
      Orchestrator.set(true)
      sure = fn _, _ -> %Decision{model: "timezone", source: :rule} end
      checked = fn _, _ -> {:ok, %Result{text: "3 PM", by: "timezone", verified: true}} end
      conn = v1("Tokyo time", decide: sure, answer: checked, orchestrator: ctx(chat: never()))
      assert Plug.Conn.get_resp_header(conn, "x-whittle-model") == ["timezone"]

      Orchestrator.set(false)
      v1("Helsinki time, then write an invite", decide: unsure(), orchestrator: ctx(chat: never()))
      assert_received {:large, %{"messages" => [%{"role" => "system", "content" => "You are an agent."}, _]}}
      refute_received :medium_asked
    end
  end

  test "local_agent has ACP look into what isn't sure, and the large model's told what was found" do
    work = Path.join(System.tmp_dir!(), "orchestrator agent #{System.unique_integer([:positive])}")
    File.mkdir_p!(work)
    on_exit(fn -> File.rm_rf!(work) end)
    Whittle.FakeLarge.start()
    Orchestrator.set(true)
    test = self()
    io = %{elicit: fn _ -> false end, progress: &send(test, {:progress, &1}), line: fn _ -> :ok end}
    chat = chat([calls([helsinki()]), calls([{"hand_to_large", %{"task" => "x"}}])])

    assert {:ok, "Hello", %{by: "orchestrator"}} =
             Whittle.MCP.Agent.run(%{"task" => "explain zz wobble Helsinki", "folder" => work}, io,
               sort: fn _ -> nil end,
               claim: fn _ -> nil end,
               coordinator: [claim: fn _ -> nil end, learned: [], orchestrator: ctx(chat: chat)]
             )

    assert_received {:large, %{"messages" => [%{"role" => "system", "content" => system} | _]}}
    assert system =~ "timezone (checked): "
    assert_received {:progress, "Orchestrator: timezone" <> _}
  end

  test "score compares both paths, and --apply turns it on only if it does better" do
    decide = fn
      "time in Oslo" -> %Decision{model: "timezone", source: :rule}
      _ -> %Decision{model: nil, source: :none}
    end

    step = fn model -> %{tool: model, model: model, outcome: :passed} end

    run = fn
      "Oslo and Lima" -> %Orchestrator.Outcome{kind: :answer, steps: [step.("timezone"), step.("timezone")]}
      "battery and airpods" -> %Orchestrator.Outcome{kind: :answer, steps: [step.("mac"), step.("bluetooth")]}
      _ -> %Orchestrator.Outcome{kind: :hand, steps: [%{tool: "hand_to_large", model: nil, outcome: :handed}]}
    end

    routing = [{"time in Oslo", "timezone"}, {"write a poem", nil}]

    compound = [
      %{request: "Oslo and Lima", calls: ["timezone", "timezone"], large: false},
      %{request: "battery and airpods", calls: ["mac", "bluetooth"], large: false}
    ]

    opts = [decide: decide, run: run, routing: routing, compound: compound, parts: [], identify: false]
    assert {:ok, said} = Score.run(opts)
    assert said =~ "routing   decider       2 of 2 right"
    assert said =~ "compound  orchestrator  2 of 2 right"
    assert said =~ "To use it: whittle orchestrator on"
    refute Orchestrator.on?()
    assert %{"better" => true, "compound" => %{"decider" => %{"right" => 0}}} = Whittle.Models.read_json(Score.file(), %{})

    assert {:ok, said} = Score.run([apply: true] ++ opts)
    assert said =~ "it's on now"
    assert Orchestrator.on?()

    Orchestrator.set(false)
    worse = fn _ -> %Orchestrator.Outcome{kind: :hand, steps: []} end
    assert {:ok, said} = Score.run([apply: true] ++ Keyword.put(opts, :run, worse))
    assert said =~ "nothing changed"
    refute Orchestrator.on?()
  end

  test "the compound set names only shared models (a copy of whittle-models is in test/fixtures), each with what it should call" do
    %{"requests" => rows} = JSON.decode!(File.read!(Path.join(Whittle.Models.priv(), "orchestrator/compound.json")))
    ours = "../fixtures/models" |> Path.expand(__DIR__) |> File.ls!()
    assert length(rows) >= 20

    for %{"request" => r, "calls" => calls, "large" => large} <- rows do
      assert is_binary(r) and is_boolean(large) and calls != []
      assert length(calls) >= 2 or large, r
      assert Enum.all?(calls, &(&1 in ours)), r
    end

    TestEnv.models(["timezone"])
    assert Score.compound() != []
    assert Enum.all?(Score.compound(), fn row -> Enum.uniq(row.calls) == ["timezone"] end)
  end

  # Each specialist as it is: whether a program checks its answer, and its kind.
  @real %{
    "timezone" => {true, "cli"},
    "maths" => {true, "cli"},
    "schedule" => {true, "cli"},
    "mac" => {false, "cli"},
    "bluetooth" => {false, "cli"},
    "docker" => {false, "cli"},
    "k8s" => {false, "cli"},
    "namer" => {false, "text"},
    "emoji" => {true, "text"},
    "plain" => {true, "text"},
    "triage" => {true, "text"}
  }

  test "a medium model that calls what each compound case needs ends as the case says, by Whittle's own rules" do
    # Whittle knows its calculator's answer by the model that's added for it.
    TestEnv.models("maths")

    specialists =
      for {name, {_, kind}} <- @real,
          do: %{tool: name, model: name, kind: kind, spec: %{name: name, description: name, inputSchema: %{type: "object"}}}

    answer = fn request, ctx ->
      case {ctx[:model], @real[ctx[:model]]} do
        {"schedule", _} -> {:ok, %Result{text: "Not run: would add a reminder", by: "schedule", proposal: %{plan: true}}}
        {model, {checked, _}} -> {:ok, %Result{text: "#{model} says so about #{request}", by: model, verified: checked}}
      end
    end

    %{"requests" => rows} = JSON.decode!(File.read!(Path.join(Whittle.Models.priv(), "orchestrator/compound.json")))

    wrong =
      for %{"request" => request, "calls" => calls, "large" => large} <- rows,
          parts = Whittle.Asks.clauses(request),
          asked = calls |> Enum.with_index() |> Enum.map(fn {m, i} -> {m, %{"request" => Enum.at(parts, i) || request}} end),
          last = if(large, do: calls([{"hand_to_large", %{"task" => request}}]), else: says("From what was found.")),
          o = Orchestrator.run(request, specialists: specialists, answer: answer, chat: chat([calls(asked), last])),
          MapSet.new(Score.answered(o.steps)) != MapSet.new(calls) or o.kind == :hand != large,
          do: request

    assert wrong == []
  end

  test "only a specialist that answered counts as called when it's scored" do
    steps = [
      %{tool: "mac", model: "mac", outcome: :error},
      %{tool: "mac", model: "mac", outcome: :unverified},
      %{tool: "bluetooth", model: "bluetooth", outcome: :error},
      %{tool: "schedule", model: "schedule", outcome: :proposed},
      %{tool: "hand_to_large", model: nil, outcome: :handed},
      %{tool: nil, model: nil, outcome: :composed}
    ]

    assert Score.answered(steps) == ["mac", "schedule"]
  end
end
