defmodule Whittle.JobsTest do
  use ExUnit.Case
  alias Whittle.{Jobs, Kit}

  setup do
    agents = Path.join(Whittle.TestEnv.home("jobs"), "agents")
    Whittle.TestEnv.put(%{"WHITTLE_AGENTS" => agents})
    {:ok, agents: agents}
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

  test "the words only settle it when every word about when was used" do
    for {request, want} <- [
          {"remind me tmrw at 8 to call mum", {"2026-12-12 08:00", "remind me to call mum"}},
          {"remind me at 9pm tonite to lock the door", {"2026-12-11 21:00", "remind me to lock the door"}},
          {"remind me tomorrow evening to pack", {"2026-12-12 18:00", "remind me to pack"}},
          {"remind me on monday morning to renew the passport", {"2026-12-14 09:00", "remind me to renew the passport"}},
          {"remind me in an hour and a half to take the bread out", {"2026-12-11 13:31", "remind me to take the bread out"}},
          {"ping me in 20 mins to check the oven", {"2026-12-11 12:21", "ping me to check the oven"}},
          {"remind me in 2 hrs to stretch", {"2026-12-11 14:01", "remind me to stretch"}},
          {"remind me at 5pm to take 2 pills", {"2026-12-11 17:00", "remind me to take 2 pills"}}
        ],
        do: assert({request, when_(request)} == {request, want})

    # Some of it is understood, and the rest isn't, so it's for a model to read.
    for request <- [
          "on the 20th at 9am remind me to pay rent",
          "remind me on dec 31 at 11pm to call grandma",
          "weekends at 10am remind me to water the plants",
          "every sunday evening remind me to plan the week",
          "remind me at 3pm on friday or saturday to call",
          "remind me last night to stretch",
          "remind me at 9 next week to call",
          "remind me on 3 january at 9 and 5 february",
          "every 2 hours on weekdays remind me to stretch"
        ],
        do: assert(match?({:unsure, _}, Jobs.at(request, @now)), request)
  end

  test "what to be reminded of is the request without when, or the asking" do
    for {request, what} <- [
          {"on the 20th at 9am remind me to pay rent", nil},
          {"ping me in 20 mins to check the oven", "check the oven"},
          {"remind me tmrw at 8 to call mum", "call mum"},
          {"nudge me tonight to take the bins out", "take the bins out"},
          {"every weekday at 9 remind me to stand up", "stand up"},
          {"set a reminder for noon to eat lunch please", "eat lunch"},
          {"in 10 minutes, remind me about the call", "the call"},
          {"can you remind me tomorrow to water the plants", "water the plants"}
        ] do
      case Jobs.plan("remind", request, nil, &run/2, @now) do
        {:ask, job, _} -> assert {request, job["what"]} == {request, what}
        {:unsure, _} -> assert {request, nil} == {request, what}
      end
    end

    assert Jobs.hint("ping me in 20 mins to check the oven") == "remind"
    assert Jobs.hint("nudge me tomorrow to call mum") == "remind"
    assert {:ask, plan} = plan("ping me in 20 mins to check the oven")
    assert Kit.shown(plan) =~ ~r/\ARemind you: check the oven\nOnce, \w+ \d+ \w+ at \d\d:\d\d\.\z/
  end

  @tag :macos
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

    assert "Look up and tell you: what time is it in tokyo\nAgain and again, every weekday at 9:00.\nNext: " <> next =
             Kit.shown(plan)

    # The next three times it runs are shown before it's set, each a weekday at 9.
    assert [_, _, _] = days = String.split(next, ", ")
    assert Enum.all?(days, &(&1 =~ ~r/\A(Mon|Tue|Wed|Thu|Fri) \d+ \w{3} 09:00\.?\z/))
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
          {"ping me in 20 mins to check the oven", "schedule"},
          {"nudge me tmrw to call mum", "schedule"},
          {"ping me every other day to water the plants", "schedule"},
          {"every weekday at 9 tell me how many prs I have", "schedule"},
          {"my reminders", "schedule"},
          {"what's scheduled", "schedule"},
          {"which docker containers are running", "docker"}
        ],
        do: assert({request, Kit.claim(request)} == {request, name})
  end
end
