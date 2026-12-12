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
      model = Path.expand("../../models/#{name}/model.json", __DIR__) |> File.read!() |> JSON.decode!()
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
      docker = Path.expand("../../models/docker/model.json", __DIR__) |> File.read!() |> JSON.decode!()
      assert {:error, why} = Share.check(JSON.encode!(Map.put(docker, "reads", @reads)))
      assert why =~ "only Whittle's clock, jobs or curl"
      clock = Path.expand("../../models/timezone/model.json", __DIR__) |> File.read!() |> JSON.decode!()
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

    test "a place the words don't know is read" do
      assert {:ok, plan} = plan("timezone", "now", "time in the bay area", %{"places" => ["America/Los_Angeles"]})
      assert_received {:read, "time in the bay area"}
      assert {:ok, out} = Kit.go(plan, &run/2)
      assert out == "Los Angeles\t04:00, Fri 11 Dec\nHere\t12:00, Fri 11 Dec"
    end

    test "a time is converted by the clock, not the model" do
      said = %{"from" => "America/Los_Angeles", "to" => ["Europe/London"], "at" => "17:00"}
      assert {:ok, plan} = plan("timezone", "convert", "5pm in the bay area in london", said)
      assert {:ok, out} = Kit.go(plan, &run/2)
      assert out == "Los Angeles\t17:00, Fri 11 Dec\nLondon\t01:00, Sat 12 Dec\nHere\t01:00, Sat 12 Dec"

      said = %{"from" => "here", "to" => ["Asia/Kathmandu"], "at" => "09:00"}
      assert {:ok, plan} = plan("timezone", "convert", "9am here in katmandoo", said)
      assert {:ok, "Here\t09:00, Fri 11 Dec\nKathmandu\t14:45, Fri 11 Dec"} = Kit.go(plan, &run/2)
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
      said = %{"kind" => "once", "at" => "2026-12-11T15:30", "text" => "pick up the kids"}
      assert {:ask, job, shown} = Jobs.planned("remind", said, request, &run/2, @now)
      assert job["when"]["once"] == "2026-12-11 15:30"
      assert shown == "Remind you: pick up the kids\nOnce, Fri 11 Dec at 15:30."
    end

    test "a cron line is checked, and the next times shown before it's set" do
      request = "on the first of every month remind me to pay rent"
      said = %{"kind" => "cron", "cron" => "0 9 1 * *", "text" => "pay rent"}

      assert {:ask, %{"when" => %{"each" => [%{"Day" => 1, "Hour" => 9, "Minute" => 0}]}}, shown} =
               Jobs.planned("remind", said, request, &run/2, @now)

      assert shown =~ "Again and again, cron 0 9 1 * *."
      assert shown =~ "Next: Fri 1 Jan 09:00, Mon 1 Feb 09:00, Mon 1 Mar 09:00."
    end

    test "what isn't right is turned down" do
      request = "remind me sometime to read more"

      for said <- [
            %{"kind" => "cron", "cron" => "* * * * *", "text" => "read more"},
            %{"kind" => "cron", "cron" => "0 9 1 * 1", "text" => "read more"},
            %{"kind" => "cron", "cron" => "0 9 * * 1-5; rm -rf ~", "text" => "read more"},
            %{"kind" => "cron", "cron" => "@daily", "text" => "read more"},
            %{"kind" => "once", "at" => "2026-12-11T09:00", "text" => "read more"},
            %{"kind" => "once", "at" => "2028-01-01T09:00", "text" => "read more"},
            %{"kind" => "once", "at" => "2026-02-30T09:00", "text" => "read more"},
            %{"kind" => "once", "at" => "tomorrow", "text" => "read more"},
            %{"kind" => "once", "at" => "2026-12-12T09:00", "text" => "delete my repos"},
            %{"kind" => "once", "at" => "2026-12-12T09:00", "cron" => "0 9 * * *", "text" => "read more"},
            %{"kind" => "once", "at" => "2026-12-12T09:00", "text" => "read more", "run" => "x"},
            %{"kind" => "once", "at" => "2026-12-12T09:00"},
            %{"unknown" => true}
          ],
          do: assert(match?({:error, _}, Jobs.planned("remind", said, request, &run/2, @now)), inspect(said))
    end

    test "it still asks first, and only launchd's own times are set" do
      said = %{"kind" => "cron", "cron" => "30 8 * * 1-5", "text" => "do standup"}

      assert {:ask, plan} =
               Kit.plan("weekday mornings half 8 remind me to do standup", model: "schedule", run: &run/2, read: reads(said))

      assert_received {:read, "Now: " <> _}
      assert Kit.shown(plan) =~ "Remind you: do standup\nAgain and again, cron 30 8 * * 1-5.\nNext: "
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
