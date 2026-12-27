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

  test "a job that opens with how often can say which stretch of time to look at" do
    for {request, says, what} <- [
          {"every friday at 4pm write up what I committed this week in this repo", "every friday at 16:00",
           "write up what I committed this week in this repo"},
          {"every weekday at 6pm summarise what I did today", "every weekday at 18:00", "summarise what I did today"},
          {"every morning find sqlite releases, then compare them with the last one", "every morning at 9:00",
           "find sqlite releases, then compare them with the last one"},
          {"every monday list the issues closed in the last 7 days", "every monday at 9:00",
           "list the issues closed in the last 7 days"}
        ] do
      assert {:ok, %{"says" => ^says}, rest} = Jobs.at(request, @now)
      assert String.trim(rest) == what
    end

    # These could be how long to go on, or another time to do it.
    for request <- [
          "every day at 9 check the weather this week",
          "every hour check the build today",
          "every friday at 4pm write up what I did until the 20th",
          "every friday write up what I did at 4pm and 6pm",
          "every monday check the build next week",
          "every monday at 9 remind me to stretch this week"
        ],
        do: assert({request, match?({:unsure, _}, Jobs.at(request, @now))} == {request, true})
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

  test "a request that opens with how often, and says what to do, is a job" do
    for yes <- [
          "every weekday at 9 summarise the news",
          "Each night at 10, review the todos in this project",
          "every monday and thursday at 4pm list open issues",
          "every 2 hours check my battery",
          "on the 1st of every month at 9 find new releases",
          "every day at 9 how many PRs do I have open",
          "every friday at 4pm write up what I did"
        ],
        do: assert(Jobs.again?(yes), yes)

    for no <- [
          "every day at 9 the build fails, why",
          "every time I save, run the tests",
          "each file needs a header",
          "every test fails on monday",
          "every weekday I walk to work",
          "every 5 minutes the server restarts",
          "write a function that runs every day at 9",
          "every day",
          "summarise the news every day"
        ],
        do: refute(Jobs.again?(no), no)

    # It's what a model's route asks for, and then nothing else it sounds like counts.
    rules = [{"later", [[["{again}"]]]}, {"github", [[["how many"], ["prs"]]]}]
    assert Whittle.Plainly.wrong([[["{again}"]]]) == nil
    assert Whittle.Plainly.find("every day at 9 how many prs do I have", rules) == "later"
    assert Whittle.Plainly.find("how many prs do I have", rules, work: false) == "github"
    assert Whittle.Plainly.said(%{"route" => %{"plainly" => [[["{again}"]]]}}) =~ "how often, and then what to do"
  end

  test "which job is meant is told by its words, and by whether it's paused" do
    for r <- ["remind me every friday at 4pm to send my hours", "remind me every day at 8 to stretch"] do
      {:ask, plan} = plan(r)
      Kit.go(plan, &run/2)
    end

    ask = fn command, request -> Jobs.plan(command, request, nil, &run/2) end
    assert {:ask, %{"id" => id}, "Pause: stretch" <> _} = ask.("pause", "pause the stretch reminder")
    assert {:error, "Nothing is paused."} = ask.("resume", "resume the stretch reminder")
    assert {:ok, "Paused" <> _} = Jobs.go("pause", %{"id" => id}, &run/2)
    assert {:ask, %{"id" => ^id}, "Set going again: stretch" <> _} = ask.("resume", "resume it")
    assert {:choose, [_, _]} = ask.("now", "run it now")
    assert {:ok, %{"id" => ^id}} = ask.("last", "what did the stretch one say")
    assert {:ok, "It hasn't run yet."} = Jobs.go("last", %{"id" => id}, &run/2)
    assert {:ok, said} = Jobs.go("now", %{"id" => id}, &run/2)
    assert said =~ "stretch"

    for {request, hint} <- [
          {"pause the standup reminder", "pause"},
          {"stop the news job for now", "pause"},
          {"resume the friday job", "resume"},
          {"run the news job now", "now"},
          {"what did my morning job say?", "last"},
          {"stop the hourly battery check", "cancel"},
          {"what's scheduled", "list"},
          {"remind me to run now", "remind"}
        ],
        do: assert({request, Jobs.hint(request)} == {request, hint})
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
