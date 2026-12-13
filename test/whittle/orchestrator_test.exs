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
      %Decision{model: nil, source: :laya}
    ]

    sure = for source <- [:rule, :learned, :laya, :sort, :named], do: %Decision{model: "timezone", source: source}

    refute Enum.any?(unsure ++ sure, &Orchestrator.takes?/1)
    Orchestrator.set(true)
    assert Enum.all?(unsure, &Orchestrator.takes?/1)
    refute Enum.any?(sure, &Orchestrator.takes?/1)
  end

  ## The loop

  test "it answers from checked specialists, and notes each step with how long it took", %{task: task} do
    chat = chat([calls([helsinki(), {"timezone", %{"request" => "time in Tokyo"}}]), says("13:30 in Helsinki, 19:30 in Tokyo.")])
    o = Orchestrator.run("time in Helsinki and Tokyo", ctx(chat: chat, task: task))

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
    o = Orchestrator.run("time in Helsinki", ctx(chat: chat([calls([helsinki()]), says("13:30.")])))
    assert_received {:chat, first, tools, wait}
    assert %{"messages" => ^first, "tools" => ^tools} = Tools.render("time in Helsinki", specialists: @specialists)
    assert wait > 0 and wait <= 20_000
    assert [%{"role" => "system", "content" => system}, %{"role" => "user", "content" => "time in Helsinki"}] = first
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

  test "it calls at most four tools, and stops when its time is up" do
    five = for _ <- 1..5, do: helsinki()
    o = Orchestrator.run("time", ctx(chat: chat([calls(five)])))
    assert %{kind: :hand, why: "it asked for more than 4 tools"} = o
    assert length(o.facts) == 4

    slow = fn _, _ -> tap({:ok, %Result{text: "13:30", by: "timezone", verified: true}}, fn _ -> Process.sleep(30) end) end
    o = Orchestrator.run("time", ctx(chat: chat([calls([helsinki()])]), answer: slow, budget: 20))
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
        decider: fn _ -> :off end,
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
      prompted(acp(ctx(chat: chat([calls([helsinki()]), says("It's 13:30 in Helsinki.")]))), "zz wobble Helsinki")
      refute_received {:large_work, _}
      assert Enum.any?(updates(), &match?(%{"content" => %{"text" => "It's 13:30 in Helsinki."}}, &1))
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
      ctx = [sort: fn _ -> nil end, decider: fn _ -> :off end, claim: fn _ -> nil end, learned: [], orchestrator: orchestrator]
      line = JSON.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: "small_model", arguments: args}})
      MCP.handle(line, fn _ -> flunk("no model was to be asked") end, ctx).result
    end

    test "small_model gives the orchestrator's checked answer, or what was found" do
      Orchestrator.set(true)
      r = mcp(%{request: "zz wobble Helsinki"}, ctx(chat: chat([calls([helsinki()]), says("13:30 there.")])))
      assert %{isError: false, structuredContent: %{model: "orchestrator", answer: "13:30 there.", handed: false}} = r

      r =
        mcp(
          %{request: "zz wobble Helsinki"},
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

      ctx = [sort: fn _ -> nil end, decider: fn _ -> :off end, claim: fn _ -> nil end, learned: []]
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

    test "the orchestrator answers only when everything was checked" do
      Orchestrator.set(true)
      conn = v1("Helsinki time", decide: unsure(), orchestrator: ctx(chat: chat([calls([helsinki()]), says("13:30.")])))
      assert Plug.Conn.get_resp_header(conn, "x-whittle-model") == ["orchestrator"]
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
             Whittle.MCP.Agent.run(%{"task" => "zz wobble Helsinki", "folder" => work}, io,
               sort: fn _ -> nil end,
               decider: fn _ -> :off end,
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

    opts = [decide: decide, run: run, routing: routing, compound: compound]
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

  test "the compound set names only models in models/, each with what it should call" do
    %{"requests" => rows} = JSON.decode!(File.read!(Path.join(Whittle.Models.priv(), "orchestrator/compound.json")))
    ours = "../../models" |> Path.expand(__DIR__) |> File.ls!()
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
end
