defmodule Whittle.LargeEffortPickTest do
  # It keeps eval runs and large models in WHITTLE_HOME.
  use ExUnit.Case, async: false
  alias Whittle.{Orchestrator, Teacher, TestEnv}
  alias Whittle.Eval.Store
  alias Whittle.Large.EffortPick
  alias Whittle.Orchestrator.{Data, Score, Tools}

  # As Muse Glimmer's recipe says: none is sent as low.
  @glimmer %{"levels" => ~w(low medium high xhigh), "default" => "xhigh", "send" => "reasoning_effort"}
  @levels %{"kind" => "llama.cpp", "thinking" => @glimmer}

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

  setup do
    TestEnv.home("effort pick", models: [])
    Process.flag(:trap_exit, true)
    :ok
  end

  ## Fakes: runs as `Whittle.Eval.Store.runs/1` gives them, no model asked.

  # A finished run at `effort`: each suite `{passed, attempts, tokens}`.
  defp run(id, effort, suites, more \\ []) do
    results =
      for {suite, {passed, n, tokens}} <- suites,
          i <- 1..n,
          do: %{
            suite: suite,
            name: "#{suite}#{i}",
            pass: i <= passed,
            metrics: %{"tokens" => tokens, "ms" => tokens * 10},
            with_skill: false
          }

    %{
      id: id,
      model: more[:model] || "glimmer",
      opts: if(effort, do: %{"effort" => effort}, else: %{}),
      finished: 1,
      results: results
    }
  end

  # As Glimmer did on a Mac: low as right as medium, with fewer tokens.
  defp low_and_medium do
    [
      run(9, "low", %{"tools" => {42, 42, 111}, "refs" => {47, 48, 76}, "json" => {18, 18, 102}}),
      run(8, "medium", %{"tools" => {41, 42, 174}, "refs" => {46, 48, 112}, "json" => {18, 18, 270}})
    ]
  end

  defp hand_tool(tools), do: Enum.find(tools, &(&1["function"]["name"] == "hand_to_large"))["function"]
  defp effort_of(tools), do: hand_tool(tools)["parameters"]["properties"]["effort"]

  ## The rule

  test "the lowest effort as right as the best: low when it matched medium, with what each took" do
    p = EffortPick.pick("glimmer", "tools", low_and_medium(), @levels)
    assert %{"effort" => "low", "from" => "evals", "for" => "glimmer"} = p

    assert [%{"level" => "low", "passed" => 107, "attempts" => 108}, %{"level" => "medium", "passed" => 105, "tokens" => medium}] =
             p["measured"]

    assert hd(p["measured"])["tokens"] < medium

    # Quick is read from JSON and refs alone.
    assert %{"effort" => "low", "measured" => [%{"attempts" => 66}, _]} =
             EffortPick.pick("glimmer", "quick", low_and_medium(), @levels)

    # Within one failed attempt per suite of the best is as good: medium one better isn't enough.
    close = [
      run(2, "low", %{"tools" => {40, 42, 50}, "refs" => {46, 48, 50}, "json" => {18, 18, 50}}),
      run(1, "medium", %{"tools" => {42, 42, 90}, "refs" => {47, 48, 90}, "json" => {18, 18, 90}})
    ]

    assert EffortPick.pick("glimmer", "tools", close, @levels)["effort"] == "low"
  end

  test "a higher effort when the lower one is clearly worse, and the lowest of those as good as the best" do
    runs = [
      run(3, "low", %{"tools" => {30, 42, 50}, "refs" => {40, 48, 50}, "json" => {15, 18, 50}}),
      run(2, "high", %{"tools" => {42, 42, 300}, "refs" => {48, 48, 300}, "json" => {18, 18, 300}}),
      run(1, "medium", %{"tools" => {42, 42, 150}, "refs" => {47, 48, 150}, "json" => {18, 18, 150}})
    ]

    assert %{"effort" => "medium", "measured" => measured} = EffortPick.pick("glimmer", "tools", runs, @levels)
    assert Enum.map(measured, & &1["level"]) == ~w(low medium high)

    said = EffortPick.said(%{"tools" => EffortPick.pick("glimmer", "tools", runs, @levels)})

    assert said =~
             "glimmer: medium for long tool work; medium did better than low, and medium did as well as high, with 50% of the tokens."
  end

  test "with one effort measured, or none, there's no evidence: the fixed guess, said as such" do
    [low, _] = low_and_medium()
    assert %{"effort" => "high", "from" => "guess"} = EffortPick.pick("glimmer", "tools", [low], @levels)
    assert %{"effort" => "none", "from" => "guess"} = EffortPick.pick("glimmer", "quick", [], @levels)
    assert %{"effort" => "high", "from" => "guess"} = EffortPick.pick(nil, "tools", low_and_medium(), @levels)

    # Runs that didn't keep their effort, or of another model, don't count; nor does an effort missing a suite.
    runs = [
      run(5, nil, %{"tools" => {1, 42, 1}, "refs" => {1, 48, 1}, "json" => {1, 18, 1}}),
      run(4, "high", %{"tools" => {1, 1, 1}})
    ]

    runs = runs ++ [run(3, "xhigh", %{"tools" => {0, 42, 1}, "refs" => {0, 48, 1}, "json" => {0, 18, 1}}, model: "qwen"), low]
    assert %{"from" => "guess", "measured" => [%{"level" => "low"}]} = EffortPick.pick("glimmer", "tools", runs, @levels)

    labels = %{
      "tools" => EffortPick.pick("glimmer", "tools", [low], @levels),
      "quick" => EffortPick.pick("glimmer", "quick", [low], @levels)
    }

    assert EffortPick.said(labels) == nil
    assert EffortPick.source(labels) =~ "high for long tool work (a fixed guess), none for a quick answer (a fixed guess)"
    assert EffortPick.source(labels) =~ "whittle eval glimmer --effort LEVEL"
  end

  test "levels sent the same way are one effort, named as it's sent, each suite from the newest run at it" do
    # none and low are both sent as low to Glimmer: one effort, so no evidence.
    runs = [
      run(3, "none", %{"tools" => {42, 42, 10}, "refs" => {48, 48, 10}, "json" => {18, 18, 10}}),
      run(2, "low", %{"tools" => {10, 42, 10}, "refs" => {10, 48, 10}, "json" => {10, 18, 10}})
    ]

    assert %{"from" => "guess", "measured" => [%{"level" => "low", "passed" => 108}]} =
             EffortPick.pick("glimmer", "tools", runs, @levels)

    # The newest at each effort, suite by suite: here tools from run 4, the rest from run 3.
    runs =
      [run(4, "low", %{"tools" => {42, 42, 10}}) | runs] ++
        [run(1, "xhigh", %{"tools" => {42, 42, 10}, "refs" => {48, 48, 10}, "json" => {18, 18, 10}})]

    assert %{"effort" => "low", "measured" => [%{"level" => "low", "passed" => 108}, %{"level" => "xhigh"}]} =
             EffortPick.pick("glimmer", "tools", runs, @levels)

    # A model it can't tell the way of sends each level as it is: two efforts.
    assert %{"from" => "evals"} = EffortPick.pick("glimmer", "tools", Enum.drop(runs, 1), %{"kind" => "openai"})
  end

  ## Labels, and what the orchestrator is told

  test "labels: the model chosen for each kind, or the default, and its effort; the tool says the evidence" do
    labels = EffortPick.labels([], runs: low_and_medium(), default: "glimmer", engine: fn _ -> @levels end)

    assert %{
             "tools" => %{"model" => nil, "for" => "glimmer", "effort" => "low", "from" => "evals"},
             "quick" => %{"effort" => "low"}
           } = labels

    said = EffortPick.said(labels)

    assert said =~
             "By the evals here, glimmer: low for long tool work, low for a quick answer; low did as well as medium, with 58% of the tokens."

    assert EffortPick.source(labels) =~ "low for long tool work (glimmer, evals at low and medium)"
    refute EffortPick.source(labels) =~ "whittle eval"

    tools = Tools.render("x", specialists: @specialists, effort: true, effort_said: said)["tools"]
    assert effort_of(tools)["description"] == said
    assert effort_of(tools)["enum"] == Whittle.Large.Effort.scale()
    # Without evidence, the wording it always had.
    assert effort_of(Tools.render("x", specialists: @specialists, effort: true)["tools"])["description"] =~ "high or xhigh"
  end

  test "in use, the orchestrator is told what the evals kept here say, and whittle orchestrator says where it came from" do
    {:ok, _} = Teacher.add("glim", "openai", at: "http://127.0.0.1:1/v1", model: "glim", thinking: @glimmer)
    Teacher.make_default("glim")
    assert Orchestrator.effort_said() =~ "a fixed guess"

    for {effort, passed} <- [{"low", 3}, {"medium", 3}] do
      id = Store.start("glim", %{}, %{}, %{"suites" => ["tools", "refs", "json"], "effort" => effort})

      for suite <- ["tools", "refs", "json"],
          i <- 1..3,
          do:
            Store.result(id, %{
              suite: suite,
              name: "c#{i}",
              attempt: 1,
              pass: i <= passed,
              metrics: %{"tokens" => if(effort == "low", do: 10, else: 40)}
            })

      Store.finish(id)
    end

    assert Orchestrator.said() =~ "as it's taught: low for long tool work (glim, evals at low and medium)"
    assert Whittle.Preflight.shown(Whittle.Preflight.parts()) =~ "evals at low and medium"

    test = self()

    chat = fn _, tools, _ ->
      send(test, {:tools, tools})
      {:ok, %{text: "", calls: [%{name: "hand_to_large", arguments: %{"task" => "x"}}]}}
    end

    Orchestrator.run("zz fix it", specialists: @specialists, chat: chat, answer: fn _, _ -> {:error, "no"} end, large: [])
    assert_received {:tools, tools}

    assert effort_of(tools)["description"] =~
             "glim: low for long tool work, low for a quick answer; low did as well as medium, with 25% of the tokens"
  end

  ## Teaching and scoring

  test "teaching rows carry the labels' effort, and the tool's evidence" do
    TestEnv.models(["timezone"])
    answer = fn _, ctx -> {:ok, %Whittle.Coordinator.Result{text: "It's 13:30.", by: ctx[:model], verified: true}} end
    labels = EffortPick.labels([], runs: low_and_medium(), default: "glimmer", engine: fn _ -> @levels end)
    labels = put_in(labels, ["quick", "effort"], "medium")

    {:ok, %{rows: rows}} =
      Data.build(
        specialists: @specialists,
        answer: answer,
        none: ["write a poem about rain"],
        large: [],
        effort: true,
        labels: labels
      )

    large = Enum.filter(rows, &(&1.kind == :large))
    assert large != []

    for %{row: row} <- large do
      [%{"function" => %{"arguments" => args}}] = List.last(row["messages"])["tool_calls"]
      {needs, _} = Enum.find(Data.large_tasks(), fn {_, text} -> text == Data.request(row) end)
      assert args["effort"] == %{"tools" => "low", "quick" => "medium"}[needs]
      assert effort_of(row["tools"])["description"] == EffortPick.said(labels)
    end
  end

  test "score: how often the orchestrator's effort is the label's, and what the evals measured at each" do
    cases = [
      %{request: "long agent task", needs: "tools", pair: 1},
      %{request: "quick rewrite", needs: "quick", pair: 1},
      %{request: "another long one", needs: "tools", pair: 2},
      %{request: "not handed", needs: "quick", pair: 2}
    ]

    labels = EffortPick.labels([], runs: low_and_medium(), default: "glimmer", engine: fn _ -> @levels end)

    run = fn
      "long agent task", _ -> %Orchestrator.Outcome{kind: :hand, effort: "low"}
      # none is sent as low: the same.
      "quick rewrite", _ -> %Orchestrator.Outcome{kind: :hand, effort: "none"}
      # Left out: its default, xhigh, never measured.
      "another long one", _ -> %Orchestrator.Outcome{kind: :hand, effort: "medium"}
      "not handed", _ -> %Orchestrator.Outcome{kind: :answer}
    end

    e = Score.efforts(cases, run, labels, engine: fn _ -> @levels end, default: "glimmer")
    assert %{"matched" => [2, 4], "tools" => [1, 2], "quick" => [1, 2], "labels" => %{"tools" => "low"}} = e
    assert %{"from" => %{"tools" => "evals", "quick" => "evals"}} = e
    # Measured at both for the three handed: medium's tokens once, low's twice, against low's three times.
    assert [chosen, wanted] = e["tokens"]
    assert chosen > wanted

    said = Score.efforts_said(e)
    assert said =~ "low for tools (by the evals), low for quick (by the evals)"
    assert said =~ "orchestrator 2 of 4 as labelled (tools 1 of 2, quick 1 of 2)"
    assert said =~ "tokens an answer at the efforts it chose"

    assert %{"skipped" => why} = Score.efforts(cases, nil, labels)
    assert Score.efforts_said(%{"skipped" => why}) =~ "can't be told"
  end
end
