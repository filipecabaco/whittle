defmodule Whittle.RetroTest do
  use ExUnit.Case, async: false
  alias Whittle.{Models, Retro}

  @right {:ok, "x", %{unchecked: []}}

  setup do
    Retro.clear()
    on_exit(fn -> Retro.undo("triage") end)
    :ok
  end

  defp wrong(why), do: {:wrong, "x", why, %{}}

  test "keys in what's noted are hidden" do
    Retro.note("triage", "medium", "it fails with key sk-abcdefghijklmnopqrstuvwx", wrong("no"))
    [a] = Retro.asked()
    refute a["request"] =~ "abcdefghij"
  end

  test "it says how each size did, and why it was wrong" do
    for n <- 1..3, do: Retro.note("triage", "tiny", "message #{n}", wrong("It gave a different answer when asked again."))
    Retro.note("triage", "medium", "a", @right)
    said = Retro.report()
    assert said =~ "triage (medium)"
    assert said =~ ~r/tiny +passed its checks 0 of 3 times/
    assert said =~ "3× It gave a different answer"
  end

  test "a size that's mostly wrong stops being tried, and one nearly always right tries smaller" do
    models = [%{"name" => "a", "kind" => "text", "size" => "medium", "ladder" => ["tiny"], "harness" => %{"check" => ["agree"]}}]
    assert [%{model: "a", ladder: []}] = Retro.proposals(models, %{"a" => %{"tiny" => %{"passed" => 3, "of" => 12}}})
    assert [] = Retro.proposals(models, %{"a" => %{"tiny" => %{"passed" => 9, "of" => 12}}})

    alone = [%{"name" => "b", "kind" => "text", "size" => "medium", "harness" => %{"check" => ["agree"]}}]

    assert [%{model: "b", ladder: ["tiny"], shadow: "tiny"}] =
             Retro.proposals(alone, %{"b" => %{"medium" => %{"passed" => 20, "of" => 20}}})

    assert [] = Retro.proposals(alone, %{"b" => %{"medium" => %{"passed" => 17, "of" => 20}}})
    # Nothing would tell if a smaller one's wrong.
    unchecked = [put_in(hd(alone), ["harness", "check"], ["voice"])]
    assert [] = Retro.proposals(unchecked, %{"b" => %{"medium" => %{"passed" => 20, "of" => 20}}})
  end

  test "a smaller size is only tried once it's seen to say the same" do
    {:ok, m} = Models.get("triage")
    for n <- 1..20, do: Retro.note("triage", "medium", "message #{n}", @right)
    Retro.note("triage", "medium", "never right", wrong("no"))
    me = self()

    answer = fn model, r ->
      said = if model["size"] == "tiny" and r == "message 3", do: "feature", else: "bug."
      tap({:ok, said, %{unchecked: []}}, fn _ -> send(me, r) end)
    end

    assert Retro.shadow(m, "tiny", answer) == {19, 20}
    refute_received "never right"
    assert Retro.same_enough?({19, 20})
    refute Retro.same_enough?({18, 20})
    refute Retro.same_enough?({10, 10})

    json = %{"name" => "j", "kind" => "writer", "harness" => %{"check" => ["json"]}}
    Retro.note("j", "tiny", "a", @right)

    spaced = fn mo, _ ->
      {:ok, if(mo["rung"], do: "```json\n{\"a\": 1}\n```", else: "```json\n{ \"a\":1 }\n```"), %{unchecked: []}}
    end

    assert Retro.shadow(Map.put(json, "size", "medium"), "tiny", spaced) == {0, 0}
    Retro.note("j", "medium", "a", @right)
    assert Retro.shadow(Map.put(json, "size", "medium"), "tiny", spaced) == {1, 1}
    # What's written at length can't be compared.
    assert Retro.shadow(%{"name" => "p", "kind" => "text", "only" => "text"}, "tiny", answer) == nil
  end

  test "only words are taken from what the larger model suggests" do
    assert {:ok, %{"more_instructions" => "Say bug.", "more_examples" => [["a", "bug"]]}} =
             Retro.parsed(~s(Sure: {"instructions": "Say bug.", "examples": [["a", "bug"]], "harness": {"check": []}}))

    assert {:error, _} = Retro.parsed(~s({"examples": [["a","b"],["a","b"],["a","b"],["a","b"]]}))
    assert {:error, _} = Retro.parsed(~s({"examples": [["a", 1]]}))
    assert {:error, _} = Retro.parsed("no")
  end

  test "a change is kept on top of the model, and can be undone, but never its checks" do
    {:ok, before} = Models.get("triage")
    Retro.keep("triage", %{"more_examples" => [["the page is blank", "bug"]], "ladder" => []})
    {:ok, now} = Models.get("triage")
    assert List.last(now["examples"]) == ["the page is blank", "bug"]
    assert now["ladder"] == []
    assert now["harness"] == before["harness"]

    File.write!(Path.join([Models.home(), "tuned", "triage.json"]), ~s({"harness": {"check": []}, "more_instructions": "x"}))
    assert Models.get("triage") == {:ok, before}

    File.write!(Path.join([Models.home(), "tuned", "triage.json"]), ~s({"ladder": ["large"]}))
    assert Models.get("triage") == {:ok, before}

    Retro.undo("triage")
    assert Models.get("triage") == {:ok, before}
  end

  test "a change is only offered if it helps with failed requests it never saw" do
    {:ok, m} = Models.get("triage")

    for n <- 1..8,
        do: Retro.note("triage", "medium", "the page is blank #{n}", wrong("It gave a different answer when asked again."))

    for n <- 1..3, do: Retro.note("triage", "medium", "thanks #{n}", @right)

    me = self()

    suggest = fn prompt ->
      tap({:ok, ~s({"instructions": "A blank page is a bug.", "examples": []})}, fn _ -> send(me, {:prompt, prompt}) end)
    end

    helped = fn model, r -> if model["instructions"] =~ "blank page" or r =~ "thanks", do: @right, else: wrong("no") end

    assert {:ok, %{"more_instructions" => "A blank page is a bug."}, %{unseen: 4, before: 0, after: 4, passed: 3}} =
             Retro.tune(m, helped, suggest)

    assert_received {:prompt, prompt}
    # Half are kept from it.
    assert prompt |> String.split("the page is blank") |> length() == 5

    assert {:error, "What the larger model suggested didn't help" <> _} = Retro.tune(m, fn _, _ -> wrong("no") end, suggest)
    # It mustn't spoil what was right.
    spoils = fn model, r ->
      if model["instructions"] =~ "blank page" and r =~ "thanks", do: wrong("no"), else: helped.(model, r)
    end

    assert {:error, _} = Retro.tune(m, spoils, suggest)
  end

  test "there must be enough to learn from" do
    {:ok, m} = Models.get("triage")
    assert {:error, _} = Retro.tune(m, fn _, _ -> @right end, fn _ -> flunk("asked") end)
  end
end
