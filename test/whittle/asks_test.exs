defmodule Whittle.AsksTest do
  use ExUnit.Case, async: false
  alias Whittle.{Asks, Coordinator, Orchestrator}
  alias Whittle.Coordinator.Decision

  setup do
    Whittle.TestEnv.home("asks", models: ["timezone", "mac", "schedule", "bluetooth", "docker", "plain"])
    :ok
  end

  # Nothing's asked, nor guessed, unless a test says so.
  defp off, do: [decider: fn _ -> :off end, sort: fn _ -> nil end, claim: fn _ -> nil end, words: fn _ -> nil end, learned: []]
  defp decide(request, ctx \\ []), do: Coordinator.decide(request, Keyword.merge(off(), ctx))

  describe "a request that asks something else too isn't settled by one model" do
    test "a rule that matched one part leaves the other: the time in Tokyo, and the battery" do
      d = decide("what time is it in tokyo and how much battery is left")
      assert %Decision{model: "timezone", source: :rule, also: ["how much battery is left"]} = d
      refute Orchestrator.sure?(d)
    end

    test "the decider or sorting model chose one, and another part asks something too" do
      request = "is it late in tokyo right now, and is my laptop going to die soon"

      for ctx <- [[decider: fn _ -> {:ok, "timezone"} end], [sort: fn _ -> "timezone" end]] do
        d = decide(request, ctx)
        assert d.model == "timezone" and d.also == ["is my laptop going to die soon"]
        refute Orchestrator.sure?(d)
      end
    end

    test "another model's own words, or a question after a question mark, ask something else" do
      assert %{model: "timezone", also: ["is my laptop going to die soon"]} =
               decide("what's the time in oslo? also, is my laptop going to die soon")

      assert %{model: "timezone", also: ["are my airpods connected"]} = decide("time in lima; are my airpods connected")
    end

    test "with the orchestrator on, it takes them" do
      Orchestrator.set(true)
      assert Orchestrator.takes?(decide("what time is it in tokyo and how much battery is left"))
      refute Orchestrator.takes?(decide("what time is it in Helsinki"))
    end
  end

  describe "a single request stays settled, as fast as it was" do
    test "one thing asked" do
      for request <- ["what time is it in Helsinki", "what time is it in tokyo?"] do
        d = decide(request, decider: fn r -> flunk("#{r} wasn't to be asked") end)
        assert %Decision{model: "timezone", source: :rule, also: []} = d
        assert Orchestrator.sure?(d)
      end
    end

    test "two parts for the same model" do
      for request <- [
            "time in tokyo and london",
            "what time is it in tokyo and what time is it in london",
            "how many hours ahead is tokyo and what time is it in lima"
          ] do
        d = decide(request)
        assert d.model == "timezone" and d.also == [], request
        assert Orchestrator.sure?(d)
      end
    end

    test "an and inside what's to be done, as in a reminder" do
      for request <- ["remind me at 9am to call mum and buy milk", "remind me tomorrow to pack and also water the plants"] do
        d = decide(request)
        assert d.model == "schedule" and d.source == :rule and d.also == [], request
        assert Orchestrator.sure?(d)
      end

      # "at 9" isn't a time Whittle's own words know, so the decider says it's schedule's.
      d = decide("remind me at 9 to call mum and buy milk", decider: fn _ -> {:ok, "schedule"} end)
      assert %Decision{model: "schedule", source: :laya, also: []} = d
      assert Orchestrator.sure?(d)
    end

    test "what's after a colon is what's worked on, not more asked" do
      assert %{model: "plain", also: []} = decide("plain words: we leverage synergies and how do we align")
    end

    test "a guess, or a model named, is never looked into" do
      assert %{source: :claim, also: []} =
               decide("time and how much battery", claim: fn _ -> "timezone" end, sort: nil)

      assert Asks.also("time in tokyo and how much battery is left", nil) == []
    end
  end

  test "parts, and which of them no specialist was asked about" do
    assert Asks.clauses("what time is it in tokyo? and how much battery is left") ==
             ["what time is it in tokyo", "how much battery is left"]

    assert Asks.unanswered("is it late in tokyo right now, and is my laptop going to die soon", ["time in Tokyo"]) ==
             ["is my laptop going to die soon"]

    assert Asks.unanswered("time in tokyo and london", ["time in tokyo", "time in london"]) == []
    assert Asks.unanswered("what time is it in tokyo", []) == []
  end

  test "whittle run, with the orchestrator off, answers the part it can and says which it didn't" do
    {:ok, out} = Whittle.CLI.command(["run", "what time is it in tokyo and how much battery is left"])
    assert out =~ "Tokyo"
    assert out =~ ~s(Not answered: "how much battery is left")

    {:ok, json} = Whittle.CLI.command(["run", "--json", "what time is it in tokyo and how much battery is left"])
    assert %{"unanswered" => ["how much battery is left"]} = JSON.decode!(json)

    # A single request is as it was.
    {:ok, out} = Whittle.CLI.command(["run", "what time is it in Helsinki"])
    refute out =~ "Not answered"
  end

  test "what the person's told when a part wasn't answered" do
    assert Asks.note([]) == nil
    note = Asks.note(["how much battery is left"])
    assert note =~ ~s(Not answered: "how much battery is left")
    assert note =~ "whittle orchestrator on"
  end
end
