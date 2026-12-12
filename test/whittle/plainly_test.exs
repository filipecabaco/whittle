defmodule Whittle.PlainlyTest do
  use ExUnit.Case, async: true
  alias Whittle.{Plainly, Share}

  @time [[["what time", "time is it"], ["{place}"]], [["world clock", "my places"]]]

  test "every group of a rule must be said, by any of its words" do
    assert Plainly.match?("what time is it in tokyo", @time)
    assert Plainly.match?("tokyo: time is it late there?", @time)
    assert Plainly.match?("show my world clock", @time)
    refute Plainly.match?("what time is it", @time)
    refute Plainly.match?("tokyo", @time)
    refute Plainly.match?("world of clocks", @time)
  end

  test "a phrase is said word by word, and a long word may be off by a letter" do
    rules = [[["remind me"], ["tomorrow", "minutes"]]]

    for said <- [
          "remind me tomorrow",
          "Remind me in 20 minuets",
          "remind me in 20 mintes",
          "remind me tomorow",
          "remind me tommorrow"
        ],
        do: assert(Plainly.match?(said, rules), said)

    # Short words aren't, and two letters off isn't a typo.
    for said <- ["remind mi tomorrow", "remind me tmorow", "me remind tomorrow"], do: refute(Plainly.match?(said, rules), said)

    assert Plainly.near?("explain", "eexplain")
    assert Plainly.near?("compare", "comprae")
    refute Plainly.near?("time", "tiem")
    refute Plainly.near?("compare", "cmoprae")
  end

  test "placeholders are what Whittle finds, and an address's words don't count" do
    assert Plainly.match?("3pm in tokyo", [[["{time}"], ["{place}"]]])
    refute Plainly.match?("tokyo", [[["{time}"], ["{place}"]]])
    assert Plainly.match?("is example.org up", [[["{address}"], ["up"]]])
    refute Plainly.match?("is it up", [[["{address}"], ["up"]]])
    refute Plainly.match?("see https://up.example.org", [[["{address}"], ["up"]]])
  end

  test "what sounds like work is never plain, typos and all, unless the rule says it" do
    for said <- [
          "EExplain the time in tokyo",
          "write a function that says what time it is in tokyo",
          "wriite code for what time is it in tokyo"
        ],
        do: refute(Plainly.match?(said, @time), said)

    assert Plainly.match?("write a function that says what time it is in tokyo", @time, work: false)
    assert Plainly.match?("write a jq command", [[["jq command"], ["write"]]])
    # Its own words aren't taken for typos of work: charge isn't change.
    assert Plainly.match?("is my mouse charge low, its battery", [[["battery", "charge"], ["mouse"]]])
  end

  test "it's plainly for one model, or none" do
    models = [{"timezone", @time}, {"other", [[["what time"], ["lunch"]]]}]
    assert Plainly.find("what time is it in tokyo", models) == "timezone"
    assert Plainly.find("what time is lunch", models) == "other"
    assert Plainly.find("what time is lunch in tokyo", models) == nil
    assert Plainly.find("hello", models) == nil
  end

  test "only a few plain words are allowed, and only the placeholders Whittle has" do
    assert Plainly.wrong(@time) == nil
    assert Plainly.wrong([[["{address}"], ["is", "are"], ["up", "down"]]]) == nil

    for {rules, why} <- [
          {[], "isn't a list"},
          {"what time", "isn't a list"},
          {List.duplicate([["a b"]], 9), "isn't a list"},
          {[[]], "isn't a list of up to"},
          {[[["a"], ["b"], ["c"], ["d"], ["e"]]], "isn't a list of up to"},
          {[[[], ["b"]]], "group"},
          {[[Enum.map(1..25, &"w#{&1} x"), ["b"]]], "group"},
          {[[["what.*time"], ["b"]]], "isn't a few plain words"},
          {[[["What time"], ["b"]]], "isn't a few plain words"},
          {[[["one two three four five"], ["b"]]], "isn't a few plain words"},
          {[[[String.duplicate("a", 41)], ["b"]]], "isn't a few plain words"},
          {[[[1], ["b"]]], "isn't a few plain words"},
          {[[["{home}"], ["b"]]], "which Whittle doesn't know"},
          {[[["{place"], ["b"]]], "which Whittle doesn't know"},
          {[[["time"]]], "one group with a single word"},
          {[[["{place}"]]], "one group with a single word"}
        ],
        do: assert({rules, (Plainly.wrong(rules) || "") =~ why} == {rules, true})
  end

  test "a shared model's plainly is checked, and shown before it's added" do
    model = fn plainly ->
      JSON.encode!(%{name: "theirs", kind: "text", about: "x", instructions: "x", examples: [], route: %{plainly: plainly}})
    end

    assert {:ok, m} = Share.check(model.(@time))
    assert Share.summary(m) =~ ~s(Takes, without asking a model, what says "what time" or "time is it" and a place)
    assert {:error, "The theirs model has a plainly rule with \"{home}\"" <> _} = Share.check(model.([[["{home}"], ["x"]]]))
    assert {:error, _} = Share.check(model.([[["a.*b"], ["x"]]]))
    assert {:error, _} = Share.check(model.(%{"x" => 1}))
  end
end
