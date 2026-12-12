defmodule Whittle.LadderTest do
  # They share what's noted.
  use ExUnit.Case, async: false
  alias Whittle.{Ladder, Models, Retro}

  @right {:ok, "bug", %{unchecked: [], tries: 0, finished: 0}}
  @wrong {:wrong, "maybe", "It gave a different answer when asked again.", %{}}

  defp model(name, more \\ %{}),
    do:
      Map.merge(
        %{
          "name" => name,
          "kind" => "text",
          "size" => "medium",
          "ladder" => ["tiny"],
          "instructions" => "Sort it.",
          "harness" => %{"check" => ["agree"]}
        },
        more
      )

  setup do
    Retro.clear()
    :ok
  end

  test "a smaller size is tried first, and a larger one only when it's wrong" do
    m = model("sorter")
    me = self()
    write = fn at -> tap(if(at["size"] == "tiny", do: @wrong, else: @right), fn _ -> send(me, {:size, at["size"]}) end) end
    assert Ladder.run(m, "it crashes", write) == @right
    assert_received {:size, "tiny"}
    assert_received {:size, "medium"}

    assert %{"tiny" => %{"passed" => 0, "of" => 1}, "medium" => %{"passed" => 1, "of" => 1}} = Retro.tally("sorter")
    assert [%{"size" => "tiny", "ok" => false, "why" => "It gave" <> _}, %{"size" => "medium", "ok" => true}] = Retro.asked()

    assert Ladder.run(m, "thanks", fn at -> tap(@right, fn _ -> send(me, {:size, at["size"]}) end) end) == @right
    assert_received {:size, "tiny"}
    refute_received {:size, "medium"}
  end

  test "a size that's mostly wrong is mostly skipped" do
    m = model("sorter")
    assert Ladder.rungs(m, %{"tiny" => %{"passed" => 2, "of" => 9}}) == {["tiny", "medium"], []}
    assert Ladder.rungs(m, %{"tiny" => %{"passed" => 2, "of" => 12}}) == {["medium"], ["tiny"]}
    assert Ladder.rungs(m, %{"tiny" => %{"passed" => 6, "of" => 12}}) == {["tiny", "medium"], []}
    # Now and then, so it can do better.
    assert Ladder.rungs(m, %{"tiny" => %{"passed" => 2, "of" => 12, "skipped" => 19}}) == {["tiny", "medium"], []}
  end

  test "if the larger one can't answer at all, what the smaller one said is kept" do
    write = fn at -> if at["size"] == "tiny", do: @wrong, else: {:error, "The larger model isn't running."} end
    assert Ladder.run(model("coder", %{"size" => "large"}), "x", write) == @wrong
  end

  test "what couldn't be checked, or didn't run, isn't held against it" do
    Retro.note("sorter", "medium", "x", {:ok, "y", %{unchecked: ["lab"]}})
    Retro.note("sorter", "medium", "x", {:error, "stopped"})
    assert Retro.tally("sorter") == %{}
  end

  test "a ladder needs something that'd tell when it's wrong, and smaller sizes" do
    assert Ladder.wrong(model("a")) == nil
    assert Ladder.wrong(model("a", %{"ladder" => ["large"]})) =~ "aren't smaller"
    assert Ladder.wrong(model("a", %{"ladder" => ["medium"]})) =~ "aren't smaller"
    assert Ladder.wrong(model("a", %{"harness" => %{"check" => ["voice"]}})) =~ "nothing that'd tell"
    assert Ladder.wrong(model("a", %{"base" => "some/model"})) =~ "one model"
    assert Ladder.wrong(model("a", %{"kind" => "cli"})) =~ "only text"
    assert Ladder.wrong(model("a", %{"ladder" => "tiny"})) =~ "list of sizes"
    assert Ladder.rungs(model("a", %{"ladder" => ["large"]}), %{}) == {["medium"], []}
  end

  test "a smaller size isn't given what was trained for its own" do
    assert Models.adapter(Ladder.at(model("plain"), "tiny")) == nil
    assert Ladder.at(model("plain"), "medium")["rung"] == nil
  end

  test "the models in the starter set that have one can use it" do
    for m <- Models.all(), m["ladder"], do: assert(Ladder.wrong(m) == nil, m["name"])
  end
end
