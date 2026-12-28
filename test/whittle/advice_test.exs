defmodule Whittle.AdviceTest do
  use ExUnit.Case, async: true
  alias Whittle.Orchestrator.Advice

  @skills [
    %{name: "bread", description: "Baking bread: dough and ovens."},
    %{name: "boats", description: "Building wooden boats."},
    %{name: "kitchen:cakes", description: "Baking cakes in ovens."}
  ]

  # What it says when shown several, then whether the one it chose fits.
  defp says(text, fits \\ true) do
    fn messages, _, _ ->
      {:ok, %{text: if(List.last(messages)["content"] =~ ~r/\ASkill: /, do: JSON.encode!(%{fits: fits}), else: text), calls: []}}
    end
  end

  test "only the closest are asked about, and only one of them is chosen" do
    assert ["bread" | _] = @skills |> Advice.near("bake bread dough") |> Enum.map(& &1.name)
    assert [%{name: "boats"}] = Advice.near([Enum.at(@skills, 1)], "a wooden boat")

    assert Advice.of("bake cakes in ovens", @skills, [], chat: says(~s({"skill": "kitchen:cakes"}))) == "kitchen:cakes"
    assert Advice.of("bake bread dough", @skills, [], chat: says("```json\n{\"skill\": \"bread\"}\n```")) == "bread"
    # One that turns out not to fit.
    assert Advice.of("bake cakes in ovens", @skills, [], chat: says(~s({"skill": "kitchen:cakes"}), false)) == nil
    # Not one it was shown, already read, no answer, or an answer of another shape.
    assert Advice.of("bake cakes in ovens", @skills, [], chat: says(~s({"skill": "pies"}))) == nil
    assert Advice.of("bake cakes in ovens", @skills, ["bread"], chat: says(~s({"skill": "bread"}))) == nil
    assert Advice.of("bake cakes in ovens", @skills, [], chat: fn _, _, _ -> {:error, "no"} end) == nil

    for odd <- [~s(["bread"]), ~s({"skill": ["bread"]}), "bread"],
        do: assert(Advice.of("bake bread", @skills, [], chat: says(odd)) == nil)
  end

  test "the model isn't asked when nothing's close, nothing was asked, or it's something pasted" do
    never = fn _, _, _ -> flunk("asked") end
    assert Advice.of("zzz qqq", @skills, [], chat: never) == nil
    assert Advice.of(nil, @skills, [], chat: never) == nil
    assert Advice.of("bake bread", [], [], chat: never) == nil
    assert Advice.of(String.duplicate("bake bread ", 300), @skills, [], chat: never) == nil
  end

  test "a server is chosen in the same way, out of all of them when they're few, and asked about once" do
    servers = [%{name: "issues", description: "Tools: list_issues"}, %{name: "mail", description: "Tools: search"}]
    test = self()

    says = fn text ->
      fn _, _, _ ->
        send(test, :asked)
        {:ok, %{text: text, calls: []}}
      end
    end

    # No word of it is in either.
    assert Advice.server("what's on my plate", servers, [], chat: says.(~s({"server": "issues"}))) == "issues"
    assert_received :asked
    refute_received :asked
    assert Advice.server("what's on my plate", servers, ["issues"], chat: says.(~s({"server": "issues"}))) == nil
    assert Advice.server("what's on my plate", servers, [], chat: says.(~s({"skill": "issues"}))) == nil
    assert Advice.server("what's on my plate", servers, [], chat: says.(~s({"server": "x"}))) == nil
    assert Advice.server("what's on my plate", [], [], chat: fn _, _, _ -> flunk("asked") end) == nil

    {servers, cases} = Advice.cases("server")
    names = Enum.map(servers, & &1.name)
    assert Enum.all?(cases, fn c -> is_list(c.want) and c.want -- names == [] end)
  end

  test "each request it's scored on names skills there are, and the score counts both kinds" do
    {skills, cases} = Advice.cases()
    names = Enum.map(skills, & &1.name)
    assert Enum.uniq(names) == names
    assert Enum.all?(cases, fn c -> c.want -- names == [] end)
    assert Enum.any?(cases, &(&1.want == []))

    {:ok, said} = Advice.score(chat: says(~s({"skill": null})))
    assert said =~ "Chose none when none fits: 15 of 15." and said =~ "Chose a skill that fits: 0 of 21."
  end
end
