defmodule Whittle.LargeChoiceTest do
  # It changes large models, evals and settings in WHITTLE_HOME.
  use ExUnit.Case, async: false
  alias Whittle.{ACP, CLI, Large, Orchestrator, Service, Teacher, TestEnv}
  alias Whittle.ACP.Answer
  alias Whittle.Coordinator.{Decision, Result}
  alias Whittle.Eval.Store
  alias Whittle.Large.Choice
  alias Whittle.Orchestrator.{Data, Schema, Score, Tools}

  setup do
    TestEnv.home("large choice", models: [])
    Process.flag(:trap_exit, true)
    :ok
  end

  ## Fakes: nothing here asks a real model, nor starts a server.

  @specialists for name <- ["timezone"],
                   do: %{
                     tool: name,
                     model: name,
                     spec: %{
                       name: name,
                       description: "#{name}, on this Mac",
                       inputSchema: %{type: "object", properties: %{request: %{type: "string"}}, required: ["request"]}
                     }
                   }

  # As `Choice.offered/1` gives them: glimmer does tool calls better, qwen reads faster.
  defp offered do
    [
      %{name: "glimmer", default: true, about: nil, evals: %{"tools" => {42, 42}, "refs" => {24, 33}, "read" => 316.6}},
      %{name: "qwen", default: false, about: nil, evals: %{"tools" => {36, 42}, "refs" => {27, 33}, "read" => 1616.9}}
    ]
    |> Enum.map(&Map.put(&1, :said, Choice.said(&1)))
  end

  defp chat(replies) do
    test = self()
    {:ok, said} = Agent.start_link(fn -> replies end)

    fn messages, tools, _ ->
      send(test, {:chat, messages, tools})
      Agent.get_and_update(said, fn [r | rest] -> {r, rest} end)
    end
  end

  defp calls(calls), do: {:ok, %{text: "", calls: Enum.map(calls, fn {name, args} -> %{name: name, arguments: args} end)}}

  defp hand(args), do: calls([{"hand_to_large", args}])

  defp run(request, replies, more) do
    Orchestrator.run(request, [specialists: @specialists, chat: chat(replies), answer: fn _, _ -> {:error, "no"} end] ++ more)
  end

  defp hand_tool(tools), do: Enum.find(tools, &(&1["function"]["name"] == "hand_to_large"))["function"]

  # A finished eval run, as `whittle eval` keeps it.
  defp evaluated(model, results) do
    run = Store.start(model, %{"said" => model}, %{"chip" => "M4"}, %{"suites" => ["tools", "speed"], "repeat" => 1})

    for {suite, name, pass, metrics} <- results,
        do: Store.result(run, %{suite: suite, name: name, attempt: 1, pass: pass, metrics: metrics})

    Store.finish(run)
  end

  ## What each is

  test "with one large model or none, nothing's offered, and hand_to_large is as it always was" do
    assert Choice.offered() == []
    {:ok, _} = Teacher.add("big", "openai", at: "http://127.0.0.1:1/v1", model: "big")
    assert Choice.offered() == []

    one = Tools.tools(@specialists)
    assert Tools.tools(@specialists, []) == one
    assert Tools.tools(@specialists, Enum.take(offered(), 1)) == one
    assert Tools.render("x", specialists: @specialists)["tools"] == one
    refute is_map_key(hand_tool(one)["parameters"]["properties"], "model")
  end

  test "each is described the same way every time, from its recipe and its latest evals, with what isn't known left out" do
    {:ok, _} = Teacher.add("qwen", "openai", at: "http://127.0.0.1:1/v1", model: "qwen")
    {:ok, _} = Teacher.add("mine", "openai", at: "http://127.0.0.1:2/v1", model: "mine")

    evaluated("qwen", [
      {"tools", "one-call", true, %{}},
      {"tools", "two-calls", false, %{}},
      {"json", "boolean", true, %{}},
      {"speed", "read-2k", true, %{"read_tps" => 1623.2}},
      {"speed", "read-8k", true, %{"read_tps" => 1616.9}},
      {"speed", "read-32k", true, %{"read_tps" => 1436.3}},
      {"speed", "write-400", true, %{"write_tps" => 49.6}},
      {"speed", "memory", true, %{"peak_mb" => 5521}}
    ])

    # A later run of only json: tools and speed still come from the one before.
    evaluated("qwen", [{"json", "boolean", false, %{}}])

    File.mkdir_p!(Large.dir("mine"))
    File.write!(Path.join(Large.dir("mine"), "recipe.json"), JSON.encode!(%{"for" => "Long coding work with tools. It's big."}))

    assert [mine, qwen] = Choice.offered()
    assert mine.said == "mine: Long coding work with tools."
    assert qwen.said == "qwen (the default): tool calls 1/2, JSON 0/1, reads ~1600 tok/s, writes ~50 tok/s, 5 GB"
    assert Choice.offered() == [mine, qwen]
  end

  test "the numbers taken at the effort a model answers at come first; else the newest, and the effort they were at" do
    run = fn effort, results ->
      %{
        model: "glimmer",
        opts: %{"effort" => effort},
        results: for({s, p} <- results, do: %{suite: s, name: "a", pass: p, with_skill: false})
      }
    end

    # Newest first: xhigh did better, but it answers at low.
    runs = [run.("xhigh", [{"tools", true}]), run.("low", [{"tools", false}, {"json", true}]), run.(nil, [{"refs", true}])]
    levels = %{"thinking" => %{"levels" => ["low", "medium", "high"]}}

    assert Choice.evals("glimmer", runs, Map.put(levels, "effort", "low")) == %{"tools" => {0, 1}, "json" => {1, 1}}
    # Set to medium: none at it, so the newest of each, and what they were at.
    medium = Choice.evals("glimmer", runs, Map.put(levels, "effort", "medium"))
    assert medium == %{"tools" => {1, 1}, "json" => {1, 1}, "refs" => {1, 1}, "effort" => "xhigh, low"}
    assert Choice.said(%{name: "glimmer", evals: medium}) == "glimmer: tool calls 1/1, JSON 1/1, refs 1/1 (at xhigh, low)"
    # xhigh is sent to it as high, so it counts as high.
    assert Choice.evals("glimmer", Enum.take(runs, 1), Map.put(levels, "effort", "high")) == %{"tools" => {1, 1}}
    # Without its engine, or with only runs that didn't keep it, nothing's said of the effort.
    assert Choice.evals("glimmer", runs) == %{"tools" => {1, 1}, "json" => {1, 1}, "refs" => {1, 1}}
    assert Choice.evals("glimmer", Enum.drop(runs, 2), levels) == %{"refs" => {1, 1}}
  end

  test "a recipe is kept for a model installed from it, so what it's for is known offline" do
    dir = Large.dir("glimmer")
    File.mkdir_p!(dir)
    file = Path.join(dir, "model.gguf")
    File.write!(file, "")
    stored = Whittle.Engine.stored()
    engine = %{"kind" => "llama.cpp", "file" => file, "port" => 8094}
    Whittle.Engine.store(Map.merge(stored, %{"large" => %{"glimmer" => engine, "qwen" => engine}, "default" => "glimmer"}))

    recipes = [%{"name" => "glimmer", "for" => "Agent work"}, %{"name" => "qwen", "for" => "Not from here"}]
    assert Large.keep(recipes) == :ok
    assert Large.about("glimmer") == "Agent work"
    # qwen's file isn't in its own folder, so it didn't come from that recipe.
    assert Large.about("qwen") == nil
  end

  test "which is right for what a request needs goes by the evals, and a tie or no numbers says nothing" do
    assert Choice.pick("tools", offered()) == "glimmer"
    assert Choice.pick("quick", offered()) == "qwen"
    [g, q] = offered()
    assert Choice.pick("tools", [g, %{q | evals: g.evals}]) == nil
    assert Choice.pick("quick", [%{g | evals: %{}}, q]) == nil
    assert Choice.chosen("qwen", offered()) == "qwen"
    assert Choice.chosen("nope", offered()) == nil
    assert Choice.chosen(nil, offered()) == nil
  end

  ## The tool

  test "with two or more, hand_to_large takes which one, as an enum, with each described" do
    tool = hand_tool(Tools.tools(@specialists, offered()))

    assert %{"type" => "string", "enum" => ["glimmer", "qwen"], "description" => about} =
             tool["parameters"]["properties"]["model"]

    assert about =~ "Leave it out for the default, glimmer."
    assert tool["parameters"]["required"] == ["task"]
    assert tool["description"] =~ "- glimmer (the default): tool calls 42/42, refs 24/33, reads ~320 tok/s"
    assert tool["description"] =~ "- qwen: tool calls 36/42, refs 27/33, reads ~1600 tok/s"

    assert Schema.check(%{"task" => "x", "model" => "qwen"}, tool["parameters"]) == :ok
    assert {:error, "model should be one of glimmer, qwen"} = Schema.check(%{"task" => "x", "model" => "x"}, tool["parameters"])
  end

  test "the orchestrator's choice is the outcome's, and shown in its steps" do
    o = run("refactor the payments module", [hand(%{"task" => "refactor", "model" => "qwen"})], large: offered())
    assert %Orchestrator.Outcome{kind: :hand, task: "refactor", large: "qwen"} = o
    assert_received {:chat, _, tools}
    assert hand_tool(tools)["parameters"]["properties"]["model"]["enum"] == ["glimmer", "qwen"]
    assert Orchestrator.steps(o) =~ "handed it to the large model qwen, which the orchestrator chose"
  end

  test "leaving it out, naming one that isn't there, or naming one where there's no choice, is the default" do
    assert %{kind: :hand, task: "x", large: nil} = run("a", [hand(%{"task" => "x"})], large: offered())

    o = run("a", [hand(%{"task" => "x", "model" => "huge"})], large: offered())
    assert %{kind: :hand, task: "x", large: nil} = o
    assert Orchestrator.steps(o) =~ "it named huge, which isn't one here, so the default"

    # Not offered (one large model, a model named, a conversation under way): still the task, to the default.
    assert %{kind: :hand, task: "x", large: nil} = run("a", [hand(%{"task" => "x", "model" => "qwen"})], large: [])
  end

  ## Where it's used

  test "whittle run --why says which large model the orchestrator chose" do
    {:ok, _} = Teacher.add("glimmer", "openai", at: "http://127.0.0.1:1/v1", model: "glimmer")
    {:ok, _} = Teacher.add("qwen", "openai", at: "http://127.0.0.1:2/v1", model: "qwen")
    Orchestrator.set(true)
    Application.put_env(:whittle, :orchestrator_chat, chat([hand(%{"task" => "x", "model" => "qwen"})]))
    on_exit(fn -> Application.delete_env(:whittle, :orchestrator_chat) end)

    assert {:ok, json} = CLI.command(["run", "--why", "--json", "--", "zz wobble the thing"])

    assert %{"by" => "orchestrator", "large" => "qwen", "large_chosen_by" => "orchestrator", "steps" => steps} =
             JSON.decode!(json)

    assert %{"large" => "qwen", "chosen_by" => "orchestrator", "step" => step} = List.last(steps)
    assert step =~ "which the orchestrator chose"
  end

  describe "over /v1" do
    setup do
      Whittle.FakeLarge.start()
      [{_, big}] = Map.to_list(Teacher.all())
      {:ok, _} = Teacher.add("fast", "openai", at: big["at"], model: "fast")
      Orchestrator.set(true)
      :ok
    end

    defp v1(model, messages, chat) do
      asked = %{model: model, messages: messages}
      conn = %{Plug.Test.conn(:post, "/v1/chat/completions", JSON.encode!(asked)) | host: "127.0.0.1"}
      unsure = fn _, _ -> %Decision{model: nil, source: :none} end

      conn
      |> Plug.Conn.put_req_header("authorization", "Bearer " <> Service.key())
      |> Service.call(
        decide: unsure,
        orchestrator: [specialists: @specialists, chat: chat, answer: fn _, _ -> {:error, "no"} end]
      )
    end

    test "with model whittle, the first message goes to the one the orchestrator chose" do
      conn = v1("whittle", [%{role: "user", content: "zz rewrite this"}], chat([hand(%{"task" => "x", "model" => "fast"})]))
      assert conn.status == 200
      assert_received {:chat, _, tools}
      assert hand_tool(tools)["parameters"]["properties"]["model"]["enum"] == ["big", "fast"]
      assert_received {:large, %{"model" => "fast"}}
    end

    test "later in a conversation, or with a model named, there's no choice and it's never overridden" do
      later = [
        %{role: "user", content: "hi"},
        %{role: "assistant", content: "Hello"},
        %{role: "user", content: "zz rewrite this"}
      ]

      v1("whittle", later, chat([hand(%{"task" => "x", "model" => "fast"})]))
      assert_received {:chat, _, tools}
      refute is_map_key(hand_tool(tools)["parameters"]["properties"], "model")
      assert_received {:large, %{"model" => "big"}}

      v1("big", [%{role: "user", content: "zz rewrite this"}], chat([hand(%{"task" => "x", "model" => "fast"})]))
      assert_received {:chat, _, tools}
      refute is_map_key(hand_tool(tools)["parameters"]["properties"], "model")
      assert_received {:large, %{"model" => "big"}}
    end
  end

  describe "over ACP" do
    defp acp(chat) do
      test = self()

      large = fn work, main ->
        send(test, {:large_work, work})
        send(main, {:update, self(), ACP.text("big says")})
      end

      orchestrator = [specialists: @specialists, chat: chat, answer: fn _, _ -> {:error, "no"} end]

      ACP.new(fn line -> send(test, {:sent, JSON.decode!(line)}) end, &Answer.give/2,
        decider: fn _ -> :off end,
        sort: fn _ -> nil end,
        large: large,
        coordinator: [claim: fn _ -> nil end, learned: [], orchestrator: orchestrator]
      )
    end

    defp say(s, m), do: ACP.handle({:line, JSON.encode!(Map.put(m, :jsonrpc, "2.0")) <> "\n"}, s)

    defp session(s, more \\ []) do
      s = say(s, %{id: 0, method: "initialize", params: %{protocolVersion: 1}})
      s = say(s, %{id: 1, method: "session/new", params: %{cwd: "/tmp", mcpServers: []}})
      assert_receive {:sent, %{"id" => 1, "result" => %{"sessionId" => id}}}

      s =
        Enum.reduce(more, s, fn m, s ->
          say(s, Map.put(m, :params, Map.put(m.params, :sessionId, id)))
        end)

      {s, id}
    end

    defp prompt(s, id, text),
      do:
        s |> say(%{id: 9, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: text}]}}) |> settle()

    defp settle(s) do
      receive do
        {kind, _, _} = m when kind in [:update, :ask, :pending] -> settle(ACP.handle(m, s))
        {:EXIT, _, _} = m -> ACP.handle(m, s)
      after
        2000 -> flunk("never finished")
      end
    end

    setup do
      {:ok, _} = Teacher.add("big", "openai", at: "http://127.0.0.1:1/v1", model: "big")
      {:ok, _} = Teacher.add("fast", "openai", at: "http://127.0.0.1:2/v1", model: "fast")
      Orchestrator.set(true)
      :ok
    end

    test "a session's first turn goes to the one the orchestrator chose" do
      {s, id} = session(acp(chat([hand(%{"task" => "x", "model" => "fast"})])))
      prompt(s, id, "zz wobble rewrite")
      assert_received {:large_work, %{model: "fast"}}
    end

    test "with a model picked for the session, there's no choice" do
      pick = %{id: 5, method: "session/set_config_option", params: %{configId: "model", value: "big"}}
      {s, id} = session(acp(chat([hand(%{"task" => "x", "model" => "fast"})])), [pick])
      prompt(s, id, "zz wobble rewrite")
      assert_received {:chat, _, tools}
      refute is_map_key(hand_tool(tools)["parameters"]["properties"], "model")
      assert_received {:large_work, %{model: "big"}}
    end
  end

  ## Scoring and teaching

  test "score: the choice is right when it matches what the evals say, against always the default" do
    cases = [
      %{request: "long agent task", needs: "tools", pair: 1},
      %{request: "quick rewrite", needs: "quick", pair: 1},
      %{request: "another quick one", needs: "quick", pair: 2}
    ]

    run = fn r, large ->
      assert large == offered()
      model = if r =~ "agent", do: "glimmer", else: if(r =~ "another", do: nil, else: "qwen")
      %Orchestrator.Outcome{kind: :hand, large: model}
    end

    c = Score.choice(cases, offered(), run)

    assert %{
             "orchestrator" => [2, 3],
             "default" => [1, 3],
             "tools" => [1, 1],
             "quick" => [1, 2],
             "wanted" => %{"tools" => "glimmer", "quick" => "qwen"}
           } = c

    assert Score.choice_said(c) =~ "orchestrator 2 of 3 right"
    assert Score.choice_said(c) =~ "always the default (glimmer) 1 of 3 right"

    no_evals = Enum.map(offered(), &%{&1 | evals: %{}})
    assert %{"skipped" => why} = Score.choice(cases, no_evals, run)
    assert why =~ "whittle eval NAME"
    assert %{"skipped" => _} = Score.choice(cases, [], run)
  end

  test "score's large requests come in pairs of what they need, and none is ever taught" do
    cases = Score.large_cases()
    assert length(cases) >= 20
    assert Enum.frequencies_by(cases, & &1.needs) |> Map.values() |> Enum.uniq() |> length() == 1

    for {_, pair} <- Enum.group_by(cases, & &1.pair), do: assert(Enum.sort(Enum.map(pair, & &1.needs)) == ["quick", "tools"])

    held = Data.held_out()
    assert Enum.all?(cases, &(Whittle.Decider.Generate.normal(&1.request) in held))
    refute Enum.any?(Data.large_tasks(), fn {_, text} -> Whittle.Decider.Generate.normal(text) in held end)
  end

  test "teaching, with two or more, hands its large requests to the right one by name, and the rest to the default" do
    TestEnv.models(["timezone", "mac"])
    specialists = for name <- ["timezone", "mac"], do: Map.merge(hd(@specialists), %{tool: name, model: name, kind: "cli"})
    answer = fn _, ctx -> {:ok, %Result{text: "It's 13:30.", by: ctx[:model], verified: true}} end
    base = [specialists: specialists, answer: answer, none: ["write a poem about rain"]]

    {:ok, %{rows: rows, counts: counts}} = Data.build([large: offered()] ++ base)
    large = Enum.filter(rows, &(&1.kind == :large))
    assert counts["large"] == length(large) and large != []

    for %{row: row} <- large do
      [%{"function" => %{"name" => "hand_to_large", "arguments" => args}}] = List.last(row["messages"])["tool_calls"]
      {needs, _} = Enum.find(Data.large_tasks(), fn {_, text} -> text == Data.request(row) end)
      assert args["model"] == %{"tools" => "glimmer", "quick" => "qwen"}[needs]
      assert hand_tool(row["tools"])["parameters"]["properties"]["model"]["enum"] == ["glimmer", "qwen"]
    end

    [none] = Enum.filter(rows, &(&1.kind == :none))
    [%{"function" => %{"arguments" => args}}] = List.last(none.row["messages"])["tool_calls"]
    refute is_map_key(args, "model")

    # With one, nothing says which, and the tools are as they were.
    {:ok, %{rows: rows}} = Data.build([large: Enum.take(offered(), 1)] ++ base)
    refute Enum.any?(rows, &(&1.kind == :large))
    assert Enum.all?(rows, &(&1.row["tools"] == Tools.tools(specialists)))
  end
end
