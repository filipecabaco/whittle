defmodule Whittle.CoordinatorAnswerTest do
  use ExUnit.Case
  alias Whittle.Coordinator
  alias Whittle.Coordinator.{Result, Rungs, Trail}

  setup do
    Whittle.TestEnv.home("coordinator answer", models: [])
    %{task: make_ref()}
  end

  # A tiny model whose answers a program can check.
  @jq %{"name" => "jq", "kind" => "text", "size" => "tiny", "harness" => %{"check" => ["json"]}}
  @plain %{"name" => "plain", "kind" => "text", "size" => "tiny"}

  # Nothing's asked or run unless a test says so.
  defp ctx(more) do
    [
      decider: fn _ -> {:ok, "jq"} end,
      sort: fn _ -> nil end,
      claim: fn _ -> nil end,
      words: fn _ -> nil end,
      learned: [],
      find: fn name -> {:ok, Enum.find([@jq, @plain], &(&1["name"] == name))} end,
      small: fn _, _, _ -> flunk("the small rung wasn't to be asked") end,
      medium: fn _, _, _ -> flunk("the medium rung wasn't to be asked") end
    ]
    |> Keyword.merge(more)
  end

  defp passes(text, size \\ "tiny"), do: fn _, _, _ -> {:ok, text, %{size: size, verified: true}} end
  defp fails(why, size \\ "tiny"), do: fn _, _, _ -> {:wrong, why, %{size: size}} end

  test "it stands at the first rung when that's right", %{task: task} do
    assert {:ok, %Result{text: "[1]", by: "jq", size: "tiny", source: :laya, verified: true, tried: [tried]}} =
             Coordinator.answer("names over 30", ctx(task: task, small: passes("[1]")))

    assert %{model: "jq", size: "tiny", outcome: :passed, request: "names over 30"} = tried
  end

  test "it goes to medium when the small one's shown to be wrong", %{task: task} do
    assert {:ok, %Result{text: "[2]", size: "medium", verified: true}} =
             Coordinator.answer("names over 30", ctx(task: task, small: fails("not json"), medium: passes("[2]", "medium")))

    assert [%{size: "tiny", outcome: :wrong, why: "not json"}, %{size: "medium", outcome: :passed}] = Coordinator.trail(task)
  end

  test "wrong everywhere is handed to a larger model, with what was tried", %{task: task} do
    assert {:escalate, [_, _], why} =
             Coordinator.answer("names over 30", ctx(task: task, small: fails("not json"), medium: fails("not json", "medium")))

    assert why =~ "jq couldn't answer it"
    assert Coordinator.summary(task) == "tiny jq failed: not json; medium jq failed: not json"
  end

  test "the medium size isn't tried where nothing could tell it was wrong", %{task: task} do
    assert {:escalate, [_], _} =
             Coordinator.answer("names over 30", ctx(task: task, small: fails("not json"), medium?: fn _ -> false end))
  end

  test "an answer nothing could check is given, and says so", %{task: task} do
    unchecked = fn _, _, _ -> {:ok, "hello", %{size: "tiny", verified: false}} end

    assert {:ok, %Result{text: "hello", verified: false}} =
             Coordinator.answer("say hi", ctx(task: task, decider: fn _ -> {:ok, "plain"} end, small: unchecked))

    assert [%{outcome: :unverified}] = Coordinator.trail(task)
  end

  test "a model that couldn't answer isn't decided on again for the same task", %{task: task} do
    assert {:escalate, _, _} = Coordinator.answer("names over 30", ctx(task: task, small: fn _, _, _ -> {:error, "no port"} end))

    # The decider still says jq, so it's passed over for what comes next.
    assert {:ok, %Result{by: "plain", source: :claim}} =
             Coordinator.answer("names over 30", ctx(task: task, sort: nil, claim: fn _ -> "plain" end, small: passes("ok")))

    assert Coordinator.summary(task) =~ "jq couldn't run: no port"
    # Another task starts afresh.
    assert {:ok, %Result{by: "jq"}} = Coordinator.answer("names over 30", ctx(task: make_ref(), small: passes("[1]")))
  end

  test "with no model to take it, it's handed over at once" do
    assert {:escalate, [], _} = Coordinator.answer("zz wobble", ctx(decider: fn _ -> {:ok, nil} end))
  end

  test "without a task, nothing's kept" do
    Trail.note(make_ref(), %{})
    before = Agent.get(Trail, &map_size/1)
    assert {:ok, %Result{tried: [_]}} = Coordinator.answer("names over 30", ctx(small: passes("[1]")))
    assert Agent.get(Trail, &map_size/1) == before
  end

  test "a task's trail goes when it's finished", %{task: task} do
    Coordinator.answer("names over 30", ctx(task: task, small: passes("[1]")))
    assert [%{outcome: :passed}] = Coordinator.finish(task)
    assert Coordinator.trail(task) == []
  end

  test "a model named, or decided already, isn't decided again", %{task: task} do
    never = fn r -> flunk("#{r} wasn't to be decided") end

    assert {:ok, %Result{by: "plain", source: :named}} =
             Coordinator.answer("say hi", ctx(task: task, model: "plain", decider: never, small: passes("hi")))

    d = %Coordinator.Decision{model: "jq", source: :sort}

    assert {:ok, %Result{by: "jq", source: :sort}} =
             Coordinator.answer("names over 30", ctx(task: make_ref(), decision: d, decider: never, small: passes("[1]")))
  end

  describe "a model that runs commands" do
    @docker %{"name" => "docker", "kind" => "cli", "commands" => [%{"name" => "ps", "run" => ["docker", "ps"]}]}
    @clock %{"name" => "timezone", "kind" => "cli", "commands" => [%{"name" => "now", "own" => "clock"}]}

    # Desk runs it as it would, with nothing real behind it.
    defp desk(model, plan, go) do
      [
        decider: fn _ -> {:ok, model["name"]} end,
        find: fn _ -> {:ok, model} end,
        small: &Rungs.small/3,
        desk: [get: fn _ -> {:ok, model} end, plan: plan, go: go, needed: fn _ -> nil end]
      ]
    end

    test "runs what only looks", %{task: task} do
      plan = fn _, _ -> {:ok, %{kit: @docker, command: hd(@docker["commands"])}} end

      assert {:ok, %Result{text: "web", by: "docker", verified: false, proposal: nil}} =
               Coordinator.answer(
                 "which containers are running",
                 ctx([task: task] ++ desk(@docker, plan, fn _ -> {:ok, "web"} end))
               )
    end

    test "gives back what changes something unrun, to put to the person", %{task: task} do
      stop = %{kit: @docker, command: %{"name" => "stop", "about" => "stop it", "change" => true}, shown: "docker stop web"}
      never = fn _ -> flunk("it ran") end

      for planned <- [{:ask, stop}, {:ok, stop}] do
        assert {:ok, %Result{proposal: ^stop, verified: false, text: text}} =
                 Coordinator.answer("stop web", ctx([task: task] ++ desk(@docker, fn _, _ -> planned end, never)))

        assert text =~ "Not run" and text =~ "docker stop web"
      end

      assert [%{outcome: :proposed}, %{outcome: :proposed}] = Coordinator.trail(task)
      assert Coordinator.summary(task) =~ "proposed a change: it would run: docker stop web"
    end

    test "what a program works out from what was read is verified", %{task: task} do
      plan = fn _, _ -> {:ok, %{kit: @clock, command: hd(@clock["commands"])}} end

      assert {:ok, %Result{text: "14:00", size: "none", verified: true}} =
               Coordinator.answer("time in tokyo", ctx([task: task] ++ desk(@clock, plan, fn _ -> {:ok, "14:00"} end)))
    end
  end

  test "medium is only for a smaller model that a program can check" do
    assert Rungs.medium?(@jq)
    refute Rungs.medium?(@plain)
    refute Rungs.medium?(Map.put(@jq, "size", "medium"))
    refute Rungs.medium?(Map.put(@jq, "kind", "command"))
  end
end
