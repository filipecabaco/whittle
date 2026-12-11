defmodule Whittle.MissedTest do
  use ExUnit.Case
  alias Whittle.{Missed, Models, Router}

  setup do
    File.rm_rf!(Models.home())
    on_exit(fn -> File.rm_rf!(Models.home()) end)
  end

  defp requests, do: Enum.map(Missed.load(), & &1["request"])

  test "notes a request once, and counts it when it's asked again" do
    Missed.add("Undo my last\ncommit")
    Missed.add("undo my last commit!")
    assert [%{"request" => "Undo my last commit", "count" => 2, "id" => 1}] = Missed.load()
  end

  test "a broken line doesn't lose the rest" do
    Missed.add("one")
    File.write!(Path.join(Models.home(), "missed.jsonl"), "{bad\n", [:append])
    assert requests() == ["one"]
  end

  test "puts like requests together" do
    for r <- ["undo my last git commit", "Explain monads", "show the last git commit"], do: Missed.add(r)
    assert [[_, _], [%{"request" => "Explain monads"}]] = Missed.groups()
  end

  test "teaching a model has the router learn it" do
    for r <- ["Frobnicate the wombat", "Frobnicate every wombat", "Frobnicate that wombat twice", "Keep me"], do: Missed.add(r)
    assert {nil, _} = Router.pick(Router.build(), "Frobnicate a wombat")
    assert {:ok, [_, _, _]} = Missed.teach("shell-helper", [1, 2, 3])
    assert {"shell-helper", _} = Router.pick(Router.build(), "Frobnicate a wombat")
    assert requests() == ["Keep me"]
  end

  test "a model changed on disk is seen at once, even at the same size" do
    :ok = Models.start("wombat", "Frobnicate it slowly")
    assert [%{"about" => "Frobnicate it slowly"}] = Models.drafts()
    file = Models.work("wombat", "model.json")
    File.write!(file, String.replace(File.read!(file), "slowly", "warmly"))
    assert [%{"about" => "Frobnicate it warmly"}] = Models.drafts()
  end

  test "a new model can't answer, or affect the others, until it's built" do
    for r <- ["undo my last git commit", "show the git log", "push this git branch"], do: Missed.add(r)
    before = Router.build()
    assert {:ok, 3} = Missed.start("git-helper", "Write one git command", [1, 2, 3])
    assert requests() == []
    assert Router.build() == before
    refute "git-helper" in Enum.map(Models.all(), & &1["name"])
    assert {:error, "git-helper is still being built" <> _} = Models.get("git-helper")
    assert Missed.draft_for("undo the last git commit") == "git-helper"
    assert Missed.draft_for("Who wrote Hamlet?") == nil
  end

  test "a mistake changes nothing" do
    Missed.add("one")
    assert {:error, _} = Missed.start("../oops", "x", [1])
    assert {:error, _} = Missed.start("shell-helper", "x", [1])
    assert {:error, _} = Missed.start("git-helper", " ", [1])
    assert {:error, _} = Missed.start("git-helper", "x", [1, 9])
    assert {:error, _} = Missed.start("git-helper", "x", [])
    assert {:error, _} = Missed.teach("nope", [1])
    assert requests() == ["one"]
    assert Models.drafts() == []
  end
end
