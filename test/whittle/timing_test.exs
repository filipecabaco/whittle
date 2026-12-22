defmodule Whittle.TimingTest do
  # It turns noting on for the whole of Whittle, so it runs alone.
  use ExUnit.Case, async: false
  alias Whittle.{Stats, TestEnv}
  alias Whittle.Coordinator.Decision
  alias Whittle.Stats.{Query, Report}

  setup do
    home = TestEnv.home("timing", models: ["git"])
    Stats.flush()
    Application.put_env(:whittle, :stats, true)
    :persistent_term.erase({Stats, :quiet})

    on_exit(fn ->
      Stats.flush()
      Application.put_env(:whittle, :stats, false)
    end)

    %{db: Stats.file(home)}
  end

  test "each stage of a request is a timed step, and where time goes is added up", %{db: file} do
    decided = %Decision{model: nil, source: :none, ms: 400, decided_at: System.monotonic_time(:millisecond)}

    Stats.request(:acp, "explain this", fn ->
      Stats.saw(:decision, decided)
      Stats.saw(:handed, why: "test")
      # Answered already, and the large model is timed all the same.
      Stats.step("load", 3000, model: "big", size: "large")

      Stats.large("big", fn first ->
        Process.sleep(20)
        first.()
        Process.sleep(20)
      end)
    end)

    Stats.flush()
    assert [%{ms: ms, steps: steps}] = Query.recent(file: file)
    # Decided before the request was noted, and still part of its time.
    assert ms >= 440
    assert Enum.map(steps, & &1.kind) == ~w(decide load large_wait large_answer)
    assert Enum.all?(steps, &is_integer(&1.ms))

    stages = Query.stages(file: file)
    assert %{stage: "large model loading", ms: 3000, requests: 1, median_ms: 3000} = hd(stages)
    assert Enum.any?(stages, &(&1.stage == "deciding" and &1.ms == 400))

    said = Report.said(Query.summary(file: file))
    assert said =~ "Where time goes"
    assert said =~ "big loading 3.0 s"
    assert said =~ "big to first words"
  end

  test "a large model that says nothing on the way is one step, even when it fails", %{db: file} do
    assert_raise RuntimeError, fn ->
      Stats.request(:v1, "hello", fn -> Stats.large("big", fn _ -> raise "gone" end) end)
    end

    Stats.flush()
    assert [%{outcome: "failed", steps: [%{kind: "large", model: "big"}]}] = Query.recent(file: file)
  end

  test "what the coordinator tried isn't counted again by the run inside it", %{db: file} do
    Stats.request(:run, "x", [outcome: fn _ -> %{outcome: "answered", steps: [%{kind: "try", ms: 90}]} end], fn ->
      Stats.step("run", 80, model: "git")
    end)

    Stats.flush()
    assert [%{steps: [%{kind: "try"}]}] = Query.recent(file: file)
  end

  test "rows noted before steps were timed still read, their time under the rest", %{db: file} do
    Stats.request(:run, "old", [outcome: fn _ -> %{outcome: "handed", steps: [%{kind: "hand", ms: 0}]} end], fn ->
      Process.sleep(10)
    end)

    Stats.flush()
    assert [%{steps: [%{kind: "hand", stage: nil}]}] = Query.recent(file: file)
    assert [%{stage: "the rest"}] = Query.stages(file: file)
  end

  test "one of a model's own examples, said as it is, needs no model to sort it" do
    never = fn said -> flunk("asked about #{said}") end
    assert %{model: "git", source: :rule} = Whittle.Decide.pick("please show me the diff", sort: never)

    for said <- ["show me the diff between the two proposals", "commit everything"] do
      assert %{source: :none} = Whittle.Decide.pick(said, sort: fn _ -> nil end), said
    end
  end
end
