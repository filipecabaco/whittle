defmodule Whittle.DecideTest do
  use ExUnit.Case, async: true
  alias Whittle.{Clock, Decide, Models}

  @asked "⠋ if I wanted to schedule a meeting at 12pm san francisco what time would I need to be UTC 6s"

  test "a whole sentence about the time needs no model" do
    assert %{model: "timezone", needs: "none"} = Decide.pick(@asked)
    assert Clock.plainly?(@asked)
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

  test "a small model is only asked about what isn't plain" do
    asked = fn text -> tap("mac", fn _ -> send(self(), {:asked, text}) end) end
    assert %{model: "timezone"} = Decide.pick(@asked, sort: asked)
    refute_received {:asked, _}
    assert %{model: nil} = Decide.pick("refactor the parser", sort: asked)
    refute_received {:asked, _}
    assert %{model: "mac", needs: "tiny"} = Decide.pick("is my laptop nearly out of juice", sort: asked, claim: fn _ -> nil end)
    assert_received {:asked, _}
    assert %{model: nil, needs: "large"} = Decide.pick("tell me a tale", sort: fn _ -> nil end, claim: fn _ -> nil end)
  end

  test "every model that answers is in one group, with what it needs" do
    said = for g <- Decide.all(), m <- g.models, do: m.name
    assert said == Enum.uniq(said)
    for m <- Models.all(), m["kind"] != "cli", do: assert(m["name"] in said)
    for g <- Decide.all(), m <- g.models, do: assert(m.needs in ~w(none tiny medium large))
    assert Decide.said() =~ ~r/to-json +medium model/
  end
end
