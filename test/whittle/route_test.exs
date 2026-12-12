defmodule Whittle.RouteTest do
  # How a request finds a model comes from the models that have been added, never from Whittle's code.
  use ExUnit.Case, async: false
  alias Whittle.{Decide, Kit, Share}

  defp add(model) do
    {:ok, m} = model |> JSON.encode!() |> Share.check()
    {:ok, _} = Share.add(m)
  end

  test "nothing is routed to a model that hasn't been added, and the sorter is only offered those that have" do
    Whittle.TestEnv.home("route", models: [])
    assert [{"none", _, _}] = Decide.offered()

    for request <- [
          "what time is it in tokyo",
          "how charged is my keyboard",
          "jq command to count the users",
          "remind me to stretch in 20 minutes",
          "is example.org up",
          "in plain words: it's idempotent",
          "triage: the export crashes"
        ] do
      assert %{model: nil} = Decide.pick(request, sort: fn _ -> nil end), request
      assert Kit.claim(request) == nil, request
    end

    Whittle.TestEnv.models(~w(timezone bluetooth shell-helper schedule curl plain triage))
    assert Decide.pick("what time is it in tokyo").model == "timezone"
    assert Decide.pick("how charged is my keyboard").model == "bluetooth"
    assert Decide.pick("jq command to count the users").model == "shell-helper"
    assert Decide.pick("in plain words: it's idempotent").model == "plain"
    assert Decide.pick("triage: the export crashes").model == "triage"
    assert Kit.claim("remind me to stretch in 20 minutes") == "schedule"
    assert Kit.claim("is example.org up") == "curl"
    assert Enum.map(Decide.offered(), &elem(&1, 0)) == ~w(bluetooth curl schedule timezone none)
  end

  test "a model's own route: its group, what the sorter's told, and words that leave no doubt" do
    Whittle.TestEnv.home("route own", models: [])

    add(%{
      name: "haiku",
      kind: "text",
      about: "Write a haiku",
      instructions: "Write a haiku about it.",
      examples: [["the sea", "waves fold into foam"]],
      route: %{group: "words", about: "poems of three lines", examples: ["a short poem about rain"], asks: ["as a haiku"]}
    })

    assert Decide.pick("say this as a haiku: autumn leaves").model == "haiku"
    assert {"haiku", "poems of three lines", ["a short poem about rain"]} in Decide.offered()
    assert [%{group: "words", models: [%{name: "haiku"}]}] = Decide.all()

    # Choosing between its one-word answers is plainly for a model that only gives those.
    add(%{
      name: "mood",
      kind: "text",
      about: "Happy or sad",
      instructions: "Say happy or sad.",
      examples: [["yay", "happy"], ["oh no", "sad"]],
      route: %{group: "words"}
    })

    assert Decide.pick(~s(happy or sad? "I lost my keys")).model == "mood"

    # A model that's added takes part in what's plain, before any model is asked.
    never = fn r -> flunk("#{r} is plain, so nothing need sort it") end
    assert Decide.pick("a haiku about the tides of lisbon", sort: fn _ -> nil end).model == nil

    add(%{
      name: "tides",
      kind: "text",
      about: "Tide times",
      instructions: "Say when the tides are.",
      examples: [["lisbon", "high at 6"]],
      route: %{plainly: [[["tide", "tides", "high tide"], ["{place}"]]]}
    })

    assert Decide.pick("when is hihg tide in lisbon", sort: never).model == "tides"
    assert Decide.pick("write a function for the tides of lisbon", sort: fn _ -> nil end).model == nil
  end
end
