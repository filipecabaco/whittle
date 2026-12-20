defmodule Whittle.ReadsTest do
  use ExUnit.Case
  alias Whittle.{Clock, Curl, Jobs, Kit, Reads, Share}

  @reads %{"instructions" => "Read it.", "examples" => [["x", ~s({"places": []})]]}

  # The clock, the scheduler and curl, each with a model that reads, whether or not the
  # one in models/ has its reading switched on.
  setup do
    home = Whittle.TestEnv.home("reads", models: [])
    agents = Path.join(home, "agents")
    Whittle.TestEnv.put(%{"WHITTLE_AGENTS" => agents})

    for name <- ~w(timezone schedule curl) do
      dir = Path.join(home, "src/#{name}")
      File.mkdir_p!(dir)
      model = Path.expand("../fixtures/models/#{name}/model.json", __DIR__) |> File.read!() |> JSON.decode!()
      reads = Map.put(model["reads"] || @reads, "on", true)
      File.write!(Path.join(dir, "model.json"), JSON.encode!(Map.put(model, "reads", reads)))
      {:ok, [model]} = Share.fetch(dir <> "/")
      {:ok, _} = Share.add(model, run: fn _, _, _ -> {"", 0} end)
    end

    :ok
  end

  # Noon in Lisbon, on Friday 11 December 2026.
  defp run("/usr/bin/readlink", _), do: {"/var/db/timezone/zoneinfo/Europe/Lisbon\n", 0}
  defp run("/bin/date", ["+%s"]), do: {"1796990400\n", 0}
  defp run("/usr/bin/id", _), do: {"501\n", 0}
  defp run({program, env}, args), do: System.cmd(program, args, env: env, stderr_to_stdout: true)
  defp run(program, args), do: System.cmd(program, args, stderr_to_stdout: true)

  # A model that reads every request as `said`, and says it was asked.
  defp reads(said) do
    me = self()

    fn _kit, input ->
      send(me, {:read, input})
      {:ok, said}
    end
  end

  defp plan(model, command, request, said),
    do: Kit.plan(request, model: model, run: &run/2, pick: fn _, _ -> command end, read: reads(said))

  describe "what a model said" do
    test "is one JSON object" do
      assert {:ok, %{"a" => 1}} = Reads.json(~s({"a": 1}))
      assert {:ok, %{"a" => 1}} = Reads.json(~s(```json\n{"a": 1}\n```))
      assert {:error, _} = Reads.json("the time is 3pm")
      assert {:error, _} = Reads.json("[1, 2]")
      assert {:error, _} = Reads.json(nil)
    end

    test "is only said back if it was said" do
      assert Reads.grounded?("call my mum", "remind me to call my mum")
      assert Reads.grounded?("call your mum", "remind me to call mum")
      refute Reads.grounded?("delete the branch", "remind me to call mum")
    end

    test "one that's off isn't asked" do
      off = %{"reads" => Map.put(@reads, "on", false)}
      assert Reads.of(off) == nil
      assert Reads.drafted(off)
      assert Reads.of(%{"reads" => @reads})
    end

    test "a model.json's reads are checked" do
      assert Reads.wrong(@reads) == nil
      assert Reads.wrong(%{"instructions" => "x", "examples" => [["a", "not json"]]})
      assert Reads.wrong(%{"instructions" => "x", "examples" => [], "run" => "rm"})
      assert Reads.wrong("x")
    end

    test "only the clock, the scheduler and curl have a model read for them" do
      docker = Path.expand("../fixtures/models/docker/model.json", __DIR__) |> File.read!() |> JSON.decode!()
      assert {:error, why} = Share.check(JSON.encode!(Map.put(docker, "reads", @reads)))
      assert why =~ "only Whittle's clock, jobs, curl or calc"
      clock = Path.expand("../fixtures/models/timezone/model.json", __DIR__) |> File.read!() |> JSON.decode!()
      assert {:ok, %{"reads" => _}} = Share.check(JSON.encode!(Map.put(clock, "reads", @reads)))
      assert {:error, _} = Share.check(JSON.encode!(Map.put(clock, "reads", %{"instructions" => 1, "examples" => []})))
    end
  end

  describe "the clock" do
    test "the words settle it when they know the place, and no model is asked" do
      assert {:ok, %{data: %{places: [{"Helsinki", "Europe/Helsinki"}]}}} =
               plan("timezone", "now", "current time in Helsinki", %{"places" => ["Asia/Tokyo"]})

      refute_received {:read, _}
      # Nowhere named is here, which the words are sure of.
      assert {:ok, %{data: %{places: []}}} = plan("timezone", "now", "what time is it", %{"places" => ["Asia/Tokyo"]})
      refute_received {:read, _}
    end

    @tag :macos
    test "a place the words don't know is read" do
      assert {:ok, plan} = plan("timezone", "now", "time in los angelos", %{"places" => ["America/Los_Angeles"]})
      assert_received {:read, "time in los angelos"}
      assert {:ok, out} = Kit.go(plan, &run/2)
      assert out == "Los Angeles\t04:00, Fri 11 Dec\nHere\t12:00, Fri 11 Dec\nDifference\tLos Angeles is 8 hours behind here"
      # A country, or a region the Mac's own list names.
      assert {:ok, _} = plan("timezone", "now", "time in morocco", %{"places" => ["Africa/Casablanca"]})
      assert {:ok, _} = plan("timezone", "now", "whats the time over in hawaii", %{"places" => ["Pacific/Honolulu"]})
    end

    test "a zone the request doesn't name is turned down, as the model may only think it knows" do
      for {request, said} <- [
            {"time in the bay area", %{"places" => ["America/Los_Angeles"]}},
            {"whats the time in bavaria", %{"places" => ["Europe/Vienna"]}},
            {"time in helsinky and in the bay area", %{"places" => ["Europe/Helsinki", "America/Los_Angeles"]}},
            {"5pm in the bay area in london", %{"from" => "Europe/London", "to" => ["America/Los_Angeles"], "at" => "17:00"}},
            {"5pm in the bay area in london", %{"from" => "America/Los_Angeles", "to" => ["Europe/London"], "at" => "17:00"}}
          ] do
        assert {:error, "Whittle doesn't know that place" <> _} = plan("timezone", "now", request, said), request
      end
    end

    @tag :macos
    test "a time is converted by the clock, not the model" do
      said = %{"from" => "Africa/Casablanca", "to" => ["Europe/London"], "at" => "17:00"}
      assert {:ok, plan} = plan("timezone", "convert", "5pm in morocco in london", said)
      assert {:ok, out} = Kit.go(plan, &run/2)

      assert out ==
               "Casablanca\t17:00, Fri 11 Dec\nLondon\t17:00, Fri 11 Dec\nHere\t17:00, Fri 11 Dec\nDifference\tCasablanca has the same time as here\nDifference\tLondon has the same time as here"

      said = %{"from" => "here", "to" => ["Asia/Kathmandu"], "at" => "09:00"}
      assert {:ok, plan} = plan("timezone", "convert", "9am here in katmandu", said)

      assert {:ok,
              "Here\t09:00, Fri 11 Dec\nKathmandu\t14:45, Fri 11 Dec\nDifference\tKathmandu is 5 hours 45 minutes ahead of here"} =
               Kit.go(plan, &run/2)
    end

    test "nothing but a time zone this Mac has gets through" do
      for said <- [
            %{"places" => ["Europe/Bavaria"]},
            %{"places" => ["../../../etc/passwd"]},
            %{"places" => ["Etc/../../etc/passwd"]},
            %{"places" => ["/usr/share/zoneinfo/Europe/Paris"]},
            %{"places" => ["CET"]},
            %{"places" => [3]},
            %{"places" => "Europe/Paris"},
            %{"places" => ["Europe/Paris"], "run" => "x"},
            %{"places" => []},
            %{"unknown" => true},
            %{"from" => "Europe/Paris", "to" => ["Asia/Tokyo"], "at" => "25:00"},
            %{"from" => "Europe/Paris", "to" => ["Asia/Nowhere"], "at" => "10:00"},
            %{"from" => "Europe/Paris", "to" => ["Asia/Tokyo"], "at" => "3pm"}
          ] do
        assert {:error, "Whittle doesn't know that place" <> _} = plan("timezone", "now", "time in narnia", said)
      end

      assert Clock.zone?("America/Argentina/Buenos_Aires")
      assert Clock.zone?("Atlantic/Reykjavik")
      refute Clock.zone?("Europe/Reykjavik")
    end

    test "with no model to read it, it says it doesn't know the place, rather than guess" do
      assert {:error, "Whittle doesn't know that place" <> _} =
               Kit.plan("time in narnia",
                 model: "timezone",
                 run: &run/2,
                 pick: fn _, _ -> "now" end,
                 read: fn _, _ -> {:error, "no"} end
               )
    end
  end

  describe "the scheduler" do
    @now ~N[2026-12-11 12:00:30]

    test "a model reads when the words can't tell, and its time is checked" do
      request = "remind me at half past 3 to pick up the kids"
      assert {:unsure, _} = Jobs.plan("remind", request, nil, &run/2, @now)
      said = %{"time" => "15:30", "text" => "pick up the kids"}
      assert {:ask, job, shown} = Jobs.planned("remind", said, request, &run/2, @now)
      assert job["when"]["once"] == "2026-12-11 15:30"
      assert shown == "Remind you: pick up the kids\nOnce, Fri 11 Dec at 15:30."
    end

    test "what the words only partly understood is the model's to read, and never a guess" do
      request = "on the 20th at 9am remind me to pay rent"
      said = %{"day" => 20, "time" => "09:00", "text" => "pay rent"}
      assert {:ask, plan} = Kit.plan(request, model: "schedule", run: &run/2, read: reads(said), now: @now)
      assert_received {:read, ^request}
      assert Kit.shown(plan) == "Remind you: pay rent\nOnce, Sun 20 Dec at 09:00."

      # It can't leave out what it was told, add what it wasn't, or keep when in the text.
      for bad <- [
            %{"day" => 20, "text" => "pay rent"},
            %{"time" => "09:00", "text" => "pay rent"},
            %{"on" => "sunday", "time" => "09:00", "text" => "pay rent"},
            %{"every" => "month", "day" => 20, "time" => "09:00", "text" => "pay rent"},
            %{"day" => 20, "time" => "09:00", "text" => "on the 20th remind me to pay rent"},
            %{"day" => 20, "month" => 1, "time" => "09:00", "text" => "pay rent"}
          ],
          do: assert(match?({:error, _}, Jobs.planned("remind", bad, request, &run/2, @now)), inspect(bad))

      assert {:error, _} =
               Jobs.planned(
                 "remind",
                 %{"on" => "today", "text" => "take the bins out"},
                 "nudge me tonight to take the bins out",
                 &run/2,
                 @now
               )

      assert {:error, _} =
               Jobs.planned(
                 "remind",
                 %{"in" => %{"minutes" => 20}, "text" => "check the oven"},
                 "ping me tomorrow to check the oven",
                 &run/2,
                 @now
               )

      # And if it can't tell, neither can Whittle.
      assert {:error, "Whittle couldn't tell when" <> _} =
               Kit.plan(request, model: "schedule", run: &run/2, read: fn _, _ -> {:error, "The model wasn't sure."} end)
    end

    test "the model says the pieces, and Whittle works out the date" do
      plan = fn said, request ->
        Jobs.planned("remind", Map.put(said, "text", "pay rent"), request <> " pay rent", &run/2, @now)
      end

      once = fn said, request -> with {:ask, %{"when" => %{"once" => at}}, _} <- plan.(said, request), do: at end

      # Friday 11 December 2026, at noon.
      assert once.(%{"in" => %{"hours" => 1, "minutes" => 30}}, "in an hour and a half") == "2026-12-11 13:31"
      assert once.(%{"on" => "tomorrow", "time" => "08:00"}, "tomorrow at 8") == "2026-12-12 08:00"
      assert once.(%{"on" => "monday"}, "on monday") == "2026-12-14 09:00"
      assert once.(%{"on" => "friday"}, "on friday") == "2026-12-18 09:00"
      assert once.(%{"day" => 20}, "on the 20th") == "2026-12-20 09:00"
      assert once.(%{"day" => 3}, "on the 3rd") == "2027-01-03 09:00"
      assert once.(%{"day" => 31, "month" => 12, "time" => "23:00"}, "on dec 31 at 11pm") == "2026-12-31 23:00"
      assert once.(%{"day" => 1, "month" => 3}, "on march 1") == "2027-03-01 09:00"
      # A time alone is the next one.
      assert once.(%{"time" => "09:00"}, "at 9") == "2026-12-12 09:00"
      assert once.(%{"time" => "17:45"}, "at 17:45") == "2026-12-11 17:45"

      each = fn said, request -> with {:ask, %{"when" => w}, _} <- plan.(said, request), do: w end

      assert %{"each" => [%{"Hour" => 9, "Minute" => 0, "Weekday" => 1} | _] = days} =
               each.(%{"every" => "weekday", "time" => "09:00"}, "every weekday at 9")

      assert length(days) == 5

      assert %{"each" => [%{"Hour" => 10, "Minute" => 0, "Weekday" => 0}, %{"Weekday" => 6}]} =
               each.(%{"every" => "weekend", "time" => "10:00"}, "weekends at 10")

      assert %{"each" => [%{"Weekday" => 2}, %{"Weekday" => 4}]} =
               each.(%{"every" => ["thursday", "tuesday"]}, "tuesdays and thursdays")

      assert %{"each" => [%{"Hour" => 7, "Minute" => 0}]} = each.(%{"every" => "day", "time" => "07:00"}, "every day at 7am")

      assert %{"each" => [%{"Day" => 1, "Hour" => 9, "Minute" => 0}]} =
               each.(%{"every" => "month", "day" => 1}, "on the first of every month")

      assert %{"seconds" => 7200} = each.(%{"every" => %{"hours" => 2}}, "every 2 hours")
    end

    test "what isn't right is turned down" do
      request = "remind me sometime to read more"

      for said <- [
            %{"every" => %{"minutes" => 1}, "text" => "read more"},
            %{"every" => %{"minutes" => 2000}, "text" => "read more"},
            %{"every" => %{"seconds" => 600}, "text" => "read more"},
            %{"every" => %{"minutes" => 15, "hours" => 1}, "text" => "read more"},
            %{"every" => %{"minutes" => 15}, "time" => "09:00", "text" => "read more"},
            %{"every" => "fortnight", "text" => "read more"},
            %{"every" => ["monday", "funday"], "text" => "read more"},
            %{"every" => "month", "text" => "read more"},
            %{"every" => "month", "day" => 32, "text" => "read more"},
            %{"every" => "weekday", "on" => "monday", "text" => "read more"},
            %{"every" => "0 9 * * 1-5; rm -rf ~", "text" => "read more"},
            %{"on" => "today", "time" => "09:00", "text" => "read more"},
            %{"on" => "yesterday", "text" => "read more"},
            %{"on" => "2026-12-12", "text" => "read more"},
            %{"on" => "monday", "day" => 3, "text" => "read more"},
            %{"day" => 30, "month" => 2, "text" => "read more"},
            %{"day" => 3, "month" => 13, "text" => "read more"},
            %{"day" => "3rd", "text" => "read more"},
            %{"month" => 3, "text" => "read more"},
            %{"time" => "25:00", "text" => "read more"},
            %{"time" => "9am", "text" => "read more"},
            %{"time" => "9:00", "text" => "read more"},
            %{"in" => %{"minutes" => 0}, "text" => "read more"},
            %{"in" => %{"minutes" => -5}, "text" => "read more"},
            %{"in" => %{"weeks" => 1}, "text" => "read more"},
            %{"in" => %{"days" => 400}, "text" => "read more"},
            %{"in" => %{"hours" => 1}, "time" => "09:00", "text" => "read more"},
            %{"in" => %{"hours" => 1}, "text" => "delete my repos"},
            %{"in" => %{"hours" => 1}, "text" => "read more", "run" => "x"},
            %{"in" => %{"hours" => 1}},
            %{"kind" => "once", "at" => "2026-12-12T09:00", "text" => "read more"},
            %{"unknown" => true}
          ],
          do: assert(match?({:error, _}, Jobs.planned("remind", said, request, &run/2, @now)), inspect(said))
    end

    test "it still asks first, and only launchd's own times are set" do
      said = %{"every" => "weekday", "time" => "08:30", "text" => "do standup"}

      assert {:ask, plan} =
               Kit.plan("weekday mornings half 8 remind me to do standup", model: "schedule", run: &run/2, read: reads(said))

      assert_received {:read, "weekday mornings half 8 remind me to do standup"}
      assert Kit.shown(plan) =~ "Remind you: do standup\nAgain and again, every weekday at 8:30.\nNext: "
      assert Jobs.all() == []
    end

    test "with no model to read it, it says when to say" do
      assert {:error, "Say when" <> _} =
               Kit.plan("remind me to call the bank", model: "schedule", run: &run/2, read: fn _, _ -> {:error, "no"} end)
    end
  end

  describe "curl" do
    test "the words settle what they know, and no model is asked" do
      assert {:ok, _} = Kit.plan("is stripe.com up", model: "curl", run: &run/2, read: reads(%{"do" => "get"}))
      refute_received {:read, _}
    end

    test "a model says what to do when the words don't" do
      said = %{"do" => "up", "url" => "https://example.org"}
      assert {:ok, plan} = Kit.plan("check if example.org is alive", model: "curl", run: &run/2, read: reads(said))
      assert plan.command["curl"] == "up"
      assert List.last(plan.argv) == "https://example.org"
    end

    test "what a model sends was said, and asks first" do
      request = "put brightness 40 to https://api.acme.com/lamp"
      said = %{"do" => "send", "url" => "https://api.acme.com/lamp", "method" => "PUT", "body" => %{"brightness" => 40}}
      assert {:ask, plan} = Kit.plan(request, model: "curl", run: &run/2, pick: fn _, _ -> "send" end, read: reads(said))
      assert "PUT" in plan.argv
      assert ~s({"brightness":40}) in plan.argv
      assert List.last(plan.argv) == "https://api.acme.com/lamp"
    end

    test "only the address in the request, and only what was said, gets through" do
      request = "put brightness 40 to https://api.acme.com/lamp"
      good = %{"do" => "send", "url" => "https://api.acme.com/lamp", "method" => "PUT", "body" => %{"brightness" => 40}}
      assert {:ok, "send", _, _} = Curl.planned(good, request)

      for bad <- [
            %{good | "url" => "https://evil.com/lamp"},
            %{good | "url" => "https://api.acme.com.evil.com/lamp"},
            %{good | "url" => "http://api.acme.com/lamp"},
            %{good | "url" => "file:///etc/passwd"},
            %{good | "body" => %{"brightness" => 41}},
            %{good | "body" => %{"brightness" => 40, "admin" => true}},
            %{good | "body" => %{"brightness" => %{"x" => 40}}},
            %{good | "body" => %{}},
            %{good | "method" => "DELETE"},
            %{good | "method" => "PATCH"},
            %{good | "do" => "exec"},
            Map.put(good, "headers", %{"Authorization" => "Bearer x"}),
            Map.put(good, "headers", %{"X-Token" => "secret"}),
            Map.put(good, "then", %{"jq" => "."}),
            %{"do" => "get", "url" => "https://api.acme.com/lamp", "body" => %{"brightness" => 40}},
            %{"do" => "up", "url" => "https://api.acme.com/lamp", "headers" => %{"brightness" => "40"}},
            %{"unknown" => true}
          ],
          do: assert(match?({:error, _}, Curl.planned(bad, request)), inspect(bad))

      assert {:error, _} =
               Curl.planned(%{"do" => "get", "url" => "https://api.github.com/repos/a/b"}, "open issues of github.com/a/b")
    end

    test "a header that was said goes, and a key only from the Keychain, to its own site" do
      request = "get https://api.acme.com/report with header Accept: text/csv using my key"
      said = %{"do" => "get", "url" => "https://api.acme.com/report", "headers" => %{"Accept" => "text/csv"}}
      assert {:ok, "get", argv, %{key: "api.acme.com"}} = Curl.planned(said, request)
      assert ["-H", "accept: text/csv"] = Enum.drop_while(argv, &(&1 != "-H")) |> Enum.take(2)
      refute "--location" in argv
      refute Enum.any?(argv, &(&1 =~ "secret"))
    end

    test "with no model to read it, it's as it was" do
      assert {:error, "Say what to send" <> _} =
               Kit.plan("post to https://acme.com/x",
                 model: "curl",
                 run: &run/2,
                 pick: fn _, _ -> "send" end,
                 read: fn _, _ -> {:error, "no"} end
               )
    end
  end
end
