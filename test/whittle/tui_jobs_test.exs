defmodule Whittle.TUIJobsTest do
  # It keeps jobs in WHITTLE_HOME, and never asks launchd: those here are written as they'd be kept.
  use ExUnit.Case
  alias Whittle.{Jobs, Models}
  alias Whittle.Jobs.Runs
  alias Whittle.TUI.{Draw, Effects, State}

  setup do
    home = Whittle.TestEnv.home("tui jobs", models: [])
    Whittle.TestEnv.put(%{"WHITTLE_AGENTS" => Path.join(home, "agents")})
    :ok
  end

  defp job(id, what, more \\ %{}) do
    at = %{"each" => [%{"Hour" => 9, "Minute" => 0}], "says" => "every day at 9:00"}
    job = Map.merge(%{"id" => id, "kind" => "remind", "what" => what, "when" => at}, more)
    Models.write_json(Path.join(Models.home(), "jobs.json"), Jobs.all() ++ [job])
    job
  end

  defp on_jobs(s \\ %State{screen: :jobs}), do: s |> State.got(Effects.run({:load, :jobs})) |> elem(0)

  defp drawn(s, size \\ {100, 30}),
    do: Draw.frame(s, size).rows |> Draw.screen_lines() |> Enum.map_join("\n", fn line -> Enum.map_join(line, &elem(&1, 0)) end)

  test "with none, it says what a job is" do
    assert drawn(on_jobs()) =~ "Nothing is scheduled"
    assert {"n", "new job"} in Draw.keys(on_jobs())
    assert {%State{screen: :jobs}, [{:load, :jobs}]} = State.key(%State{}, "8")
  end

  test "jobs are listed with when they're next, how they went, and all they said" do
    one = job("aa11", "stretch")
    job("bb22", "drink", %{"paused" => true})
    long = Enum.map_join(1..60, "\n", &"line #{&1}")
    Runs.finish(Runs.start(one), %{ok: true, said: long, refused: [%{"what" => "Run rm x", "why" => "only looks"}]})
    Runs.finish(Runs.start(%{"id" => "cc33", "kind" => "remind", "what" => "long gone"}), %{ok: false, said: "No."})

    s = on_jobs()
    text = drawn(s)
    assert text =~ ~r/stretch .*09:00 .*done, 1 refused/
    assert text =~ ~r/drink .*paused .*not run yet/
    assert text =~ ~r/long gone .*over .*failed/
    assert text =~ "1 going"
    assert text =~ ~r/… \d+ more lines: enter/
    for size <- [{60, 14}, {80, 24}, {200, 60}], do: assert(drawn(s, size) =~ "stretch")

    {reading, []} = State.key(s, "Enter")
    assert {:details, %{lines: lines}} = reading.mode
    assert "line 60" in lines and "  Run rm x" in lines

    # One that's gone can only be read.
    {gone, []} = State.key(s, "G")
    assert State.picked(gone)["gone"]
    for k <- [" ", "s", "x"], do: assert({^gone, []} = State.key(gone, k))
    refute Enum.any?(Draw.keys(gone), &(elem(&1, 0) in ["space", "s", "x"]))
  end

  test "pausing is one key, as it puts it back; doing it now and cancelling ask" do
    job("aa11", "stretch")
    s = on_jobs()
    assert {_, [{:job, :pause, "aa11"}]} = State.key(s, " ")
    {paused, _} = State.got(s, {:jobs, [Map.put(hd(s.jobs), "paused", true)]})
    assert {_, [{:job, :resume, "aa11"}]} = State.key(paused, " ")

    assert {%{mode: {:confirm, _}} = asking, []} = State.key(s, "x")
    assert {_, [{:job, :cancel, "aa11"}]} = State.key(asking, "y")
    assert {%{mode: :list}, []} = State.key(asking, "n")

    assert {%{mode: {:confirm, _}} = asking, []} = State.key(s, "s")
    assert {%{mode: :job} = going, [{:job_now, "aa11"}]} = State.key(asking, "y")
    run = Runs.finish(Runs.start(hd(s.jobs)), %{ok: true, said: "stretch"})
    assert {%{job: nil, mode: {:details, %{lines: lines}}}, [{:load, :jobs}]} = State.got(going, {:job_ran, run})
    assert "stretch" in lines
    # Hidden, and something else being read, it only says so.
    {hidden, []} = State.key(going, "Escape")
    assert {%{mode: :help, flash: "stretch: done."}, _} = State.got(%{hidden | mode: :help}, {:job_ran, run})
  end

  test "a new one is worked out, shown, and set only with a yes" do
    {s, []} = State.key(on_jobs(), "n")

    s =
      Enum.reduce(
        String.graphemes("every day at 9") ++ ["Enter"] ++ String.graphemes("what time is it in tokyo") ++ ["Enter"],
        s,
        &elem(State.key(&2, &1), 0)
      )

    assert {%{mode: {:busy, _}} = s, [{:draft_job, ["every day at 9", "what time is it in tokyo", ""]} = effect]} =
             State.key(s, "Enter")

    assert {:drafted_job, {:error, _}} = said = Effects.run(effect)
    assert {%{mode: {:message, _}}, []} = State.got(s, said)

    draft = %{"kind" => "remind", "what" => "x", "when" => %{"says" => "every day"}}
    {s, []} = State.got(s, {:drafted_job, {:ok, draft, "Remind you: x"}})
    assert {:confirm, %{lines: ["Remind you: x"]}} = s.mode
    assert {%{mode: :list}, []} = State.key(s, "n")
    assert {_, [{:set_job, ^draft}]} = State.key(s, "y")
    assert Jobs.all() == []
  end
end
