defmodule Whittle.JobsTest do
  use ExUnit.Case
  alias Whittle.{Jobs, Kit}

  setup do
    dir = Path.join(System.tmp_dir!(), "jobs test #{System.unique_integer([:positive])}")
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", dir)
    System.put_env("WHITTLE_AGENTS", Path.join(dir, "agents"))

    on_exit(fn ->
      if old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")
      System.delete_env("WHITTLE_AGENTS")
      File.rm_rf!(dir)
    end)

    {:ok, agents: Path.join(dir, "agents")}
  end

  # A Friday.
  @now ~N[2026-12-11 12:00:30]

  defp when_(request) do
    with {:ok, at, rest} <- Jobs.at(request, @now),
         do: {at["once"] || at["seconds"] || at["each"], rest |> String.replace(~r/\s+/, " ") |> String.trim()}
  end

  # launchd is never really asked.
  defp run(program, args) do
    send(self(), {Path.basename(program), args})
    if program == "/usr/bin/id", do: {"501\n", 0}, else: {"", 0}
  end

  defp plan(request), do: Kit.plan(request, model: "schedule", run: &run/2, pick: fn _, _ -> "none" end)

  test "knows when" do
    weekdays = for d <- 1..5, do: %{"Hour" => 9, "Minute" => 0, "Weekday" => d}

    for {request, want} <- [
          {"remind me in 20 minutes to stretch", {"2026-12-11 12:21", "remind me to stretch"}},
          {"remind me in an hour", {"2026-12-11 13:01", "remind me"}},
          {"remind me in half an hour", {"2026-12-11 12:31", "remind me"}},
          {"remind me at 5pm to leave", {"2026-12-11 17:00", "remind me to leave"}},
          {"remind me at 9 to eat", {"2026-12-12 09:00", "remind me to eat"}},
          {"remind me tomorrow to call ana", {"2026-12-12 09:00", "remind me to call ana"}},
          {"remind me on friday at 16:30", {"2026-12-18 16:30", "remind me"}},
          {"remind me tonight at 8 to read", {"2026-12-11 20:00", "remind me to read"}},
          {"remind me on 3 january at noon", {"2027-01-03 12:00", "remind me"}},
          {"remind me on 2026-12-24 to wrap gifts", {"2026-12-24 09:00", "remind me to wrap gifts"}},
          {"every weekday at 9 tell me the prs", {weekdays, "tell me the prs"}},
          {"every morning say hi", {[%{"Hour" => 9, "Minute" => 0}], "say hi"}},
          {"every monday and thursday at 4pm x",
           {[%{"Hour" => 16, "Minute" => 0, "Weekday" => 1}, %{"Hour" => 16, "Minute" => 0, "Weekday" => 4}], "x"}},
          {"check it every 2 hours", {7200, "check it"}},
          {"0 9 * * 1-5 x", {weekdays, "x"}},
          {"*/15 * * * * x", {for(m <- [0, 15, 30, 45], do: %{"Minute" => m}), "x"}}
        ],
        do: assert({request, when_(request)} == {request, want})

    for request <- [
          "remind me to stretch",
          "every minute x",
          "* * * * * x",
          "0 25 * * * x",
          "0 9 1 * 1 x",
          "remind me on 31 february",
          "remind me on 2025-01-01 at 9",
          "remind me today at 9am"
        ],
        do: assert({_, {:error, _}} = {request, when_(request)})
  end

  test "asks first, and then launchd has it", %{agents: agents} do
    assert {:ask, plan} = plan("remind me in 20 minutes to delete <the> \"branch\" & rest")
    assert Kit.shown(plan) =~ ~s(Remind you: delete <the> "branch" & rest\nOnce, )
    assert Jobs.all() == []
    refute File.exists?(agents)
    assert {:ok, "Set for" <> _} = Kit.go(plan, &run/2)
    assert [%{"id" => id}] = Jobs.all()
    file = Path.join(agents, "whittle.job.#{id}.plist")
    assert_received {"launchctl", ["bootstrap", "gui/501", ^file]}
    assert {_, 0} = System.cmd("/usr/bin/plutil", ["-lint", file])
    assert {:ok, plan} = plan("what reminders do I have")
    assert {:ok, out} = Kit.go(plan, &run/2)
    assert out =~ "branch"

    # When it's time, it says so and then it's gone.
    Jobs.run(id, &run/2)
    assert_received {"osascript", ["-e", script, "Reminder", text]}
    assert text =~ "branch"
    refute script =~ "branch"
    assert_received {"launchctl", ["bootout", _]}
    assert Jobs.all() == []
    refute File.exists?(file)
  end

  test "one that repeats stays, until it's cancelled", %{agents: agents} do
    {:ask, plan} = plan("remind me every friday at 4pm to send my hours")
    Kit.go(plan, &run/2)
    [%{"id" => id}] = Jobs.all()
    Jobs.run(id, &run/2)
    assert [_] = Jobs.all()
    {:ask, plan} = plan("remind me every day at 8 to stretch")
    Kit.go(plan, &run/2)
    assert {:choose, _, [_, _]} = plan("cancel a reminder")
    assert {:ask, plan} = plan("cancel the stretch reminder")
    assert Kit.shown(plan) =~ "stretch"
    Kit.go(plan, &run/2)
    assert [%{"what" => "send my hours"}] = Jobs.all()
    assert length(File.ls!(agents)) == 1
  end

  test "says what it will look up, if it can" do
    assert {:ask, plan} = plan("every weekday at 9 tell me what time is it in tokyo")
    assert Kit.shown(plan) == "Look up and tell you: what time is it in tokyo\nAgain and again, every weekday at 9:00."
    assert {:error, "Whittle has nothing" <> _} = plan("every day at 9 tell me a joke")
  end

  test "one launchd refuses isn't kept", %{agents: agents} do
    {:ask, plan} = plan("remind me in 5 minutes")

    assert {:error, "The Mac wouldn't" <> _} =
             Kit.go(plan, fn
               "/usr/bin/id", _ -> {"501", 0}
               _, _ -> {"no", 5}
             end)

    assert Jobs.all() == []
    assert File.ls!(agents) == []
  end

  test "the right model is asked" do
    for {request, name} <- [
          {"remind me in 5 minutes to eat", "schedule"},
          {"remind me to check docker at 5pm", "schedule"},
          {"every weekday at 9 tell me how many prs I have", "schedule"},
          {"my reminders", "schedule"},
          {"what's scheduled", "schedule"},
          {"which docker containers are running", "docker"}
        ],
        do: assert({request, Kit.claim(request)} == {request, name})
  end
end
