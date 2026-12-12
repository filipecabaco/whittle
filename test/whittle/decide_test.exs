defmodule Whittle.DecideTest do
  use ExUnit.Case, async: true
  alias Whittle.{Decide, Models}

  @asked "⠋ if I wanted to schedule a meeting at 12pm san francisco what time would I need to be UTC 6s"

  test "a whole sentence about the time needs no model" do
    assert %{model: "timezone", needs: "none", why: "That's plainly what it asks."} = Decide.pick(@asked)
  end

  test "work that mentions the time is for a larger one" do
    for said <- [
          "write a function that says what time it is in tokyo and lisbon",
          "fix the bug where the meeting shows 3pm in london instead of UTC",
          "add a world clock component showing what time it is in berlin"
        ],
        do: assert(%{model: nil, needs: "large"} = Decide.pick(said))
  end

  test "what's to be turned into something else is plain from how it starts" do
    assert Decide.pick("turn this into json: Ana is 30").model == "to-json"
    assert Decide.pick("say this in plain words: we leverage synergies").model == "plain"
    assert Decide.pick(~s(is this a bug, feature, question or thanks? "the export button does nothing")).model == "triage"
    assert Decide.pick("fix the code that returns json: it crashes").model == nil
    assert Decide.pick("write the docs in plain english").model == nil
  end

  test "a small model is only asked about what isn't plain, and then it's what it says" do
    asked = fn text -> tap("mac", fn _ -> send(self(), {:asked, text}) end) end
    off = fn _ -> :off end
    assert %{model: "timezone"} = Decide.pick(@asked, sort: asked, decider: off)
    refute_received {:asked, _}

    # What only looks like something, and what looks like work, is the model's to say.
    never = fn r -> flunk("#{r} isn't for a guess") end

    assert %{model: "mac", needs: "tiny"} =
             Decide.pick("is my laptop nearly out of juice", sort: asked, decider: off, claim: never)

    assert_received {:asked, _}
    assert %{model: "mac"} = Decide.pick("refactor the parser", sort: asked, decider: off, claim: never)
    assert_received {:asked, "refactor the parser"}
    assert %{model: nil, needs: "large"} = Decide.pick("tell me a tale", sort: fn _ -> nil end, decider: off, claim: never)

    # The decider in use comes before the sort that's given.
    assert %{model: "docker"} = Decide.pick("tell me a tale", sort: never, decider: fn _ -> {:ok, "docker"} end, claim: never)

    # Too long, or code, is for a larger one without asking.
    assert %{model: nil} = Decide.pick("check this `x = 1`", sort: never, decider: off)
    assert %{model: nil} = Decide.pick(String.duplicate("word ", 41), sort: never, decider: off)
  end

  test "with no model to ask, it's a guess from what it's like, and what looks like work is for a larger one" do
    off = fn _ -> :off end

    assert %{model: "docker", why: "It's like what that's for."} =
             Decide.pick("zz thing", decider: off, claim: fn _ -> "docker" end)

    assert %{model: nil} = Decide.pick("refactor the parser", decider: off, claim: fn _ -> "docker" end)
    assert %{model: nil} = Decide.pick("hi", decider: off, claim: fn _ -> "docker" end)

    for said <- ["fix the docker container", "why is my battery draining", "add a timezone column", "git status\nthen that"],
        do: assert(%{model: nil} = Decide.pick(said, decider: off, claim: fn _ -> "docker" end), said)

    for said <- [
          "which docker containers are running",
          "how much battery is left",
          "git status",
          "any PRs waiting for my review?"
        ],
        do: assert(%{model: "docker"} = Decide.pick(said, decider: off, claim: fn _ -> "docker" end), said)
  end

  test "words in a model's own plainly leave no doubt, typos and all, and work never is" do
    for {said, model} <- [
          {"what time is it in tokyo", "timezone"},
          {"waht time is it in tokyo", "timezone"},
          {"3pm london in new york", "timezone"},
          {"how charged is my keyboard", "bluetooth"},
          {"hwo much battery left on my headpohnes", "bluetooth"},
          {"jq command to count the users", "shell-helper"},
          {"remind me to stretch in 20 minutes", "schedule"},
          {"remind me to stretch in 20 minuets", "schedule"},
          {"is example.org up", "curl"},
          {"status code of acme.com/login", "curl"},
          {"which continers are running", "docker"}
        ],
        do: assert({^said, %{model: ^model}} = {said, Decide.pick(said, sort: fn _ -> nil end, decider: fn _ -> :off end)})

    for said <- [
          "EExplain the time in tokyo",
          "write a function that says what time it is in tokyo",
          "wriite a function that says what time it is in tokyo",
          "comprae the headphones battery with the keyboard battery",
          "a tool that cleans up git branches",
          "How docker works",
          "compare curl with wget"
        ],
        do: assert({^said, %{model: nil}} = {said, Decide.pick(said, sort: fn _ -> nil end, decider: fn _ -> :off end)})
  end

  test "every model that answers is in one group, with what it needs" do
    said = for g <- Decide.all(), m <- g.models, do: m.name
    assert said == Enum.uniq(said)
    for m <- Models.all(), m["kind"] != "cli", do: assert(m["name"] in said)
    for g <- Decide.all(), m <- g.models, do: assert(m.needs in ~w(none tiny medium large))
    assert Decide.said() =~ ~r/to-json +medium model/
  end
end
