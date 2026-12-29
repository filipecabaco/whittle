defmodule Whittle.Shell.TrialTest do
  use ExUnit.Case, async: true
  alias Whittle.Shell.Trial

  @plants ~s([{"name":"Fern","size":3},{"name":"Moss","size":1}])
  @files [{"data/plants.json", @plants}]

  defp never, do: fn _ -> flunk("the model wasn't to be asked again") end
  defp says(command), do: fn _ -> {:ok, command} end
  defp better(command, request, again \\ never()), do: Trial.better(command, request, @files, again)

  test "what can't be tried is left as it was" do
    for {command, files} <- [
          {"jq '.x' plants.json", []},
          {"curl -s http://localhost:1/x | jq '.x'", @files},
          {"jq '.x'", @files},
          {"jq --arg n Fern '.[] | select(.name == $n)' data/plants.json", @files},
          {"jq '.x' data/plants.json", [{"a/plants.json", "[]"}, {"data/plants.json", "[]"}]}
        ] do
      assert Trial.check(command, "print x", files) == :untried
      assert Trial.better(command, "print x", files, never()) == {:ok, command, nil}
    end

    # They said there's another file, which Whittle wasn't given.
    assert Trial.check("jq -s add data/plants.json more.json", "add more.json to it", @files) == :untried
  end

  @tag :macos
  test "one that works is given as it is" do
    assert better("jq length data/plants.json", "how many plants?") == {:ok, "jq length data/plants.json", nil}
  end

  @tag :macos
  test "the wrong shape is put right without a model" do
    for {wrote, request, want} <- [
          {"jq -r 'map(.name)' data/plants.json", "print the names, one per line, as plain text",
           "jq -r 'map(.name) | .[]' data/plants.json"},
          {"jq 'map(.name)' data/plants.json", "print the names, one per line, as plain text",
           "jq -r 'map(.name) | .[]' data/plants.json"},
          {"jq -c . data/plants.json", "print each plant as compact JSON, one per line", "jq -c '.[]' data/plants.json"},
          {"jq '.[0].name' data/plants.json", "print the first name as plain text", "jq -r '.[0].name' data/plants.json"},
          {"jq '.[].name' data/plants.json", "print the names as a JSON array", "jq '[.[].name]' data/plants.json"},
          {"jq '.[]' data/plants.json | jq .name", "print the names as a JSON array", nil}
        ] do
      {:ok, command, note} = better(wrote, request)
      if want, do: assert({command, note} == {want, nil}), else: assert({command, note != nil} == {wrote, true})
    end
  end

  @tag :macos
  test "a shape it can't put right is given with what's wrong, not asked for again" do
    wrote = "jq 'map({(.name): .size})' data/plants.json"
    assert {:ok, ^wrote, note} = better(wrote, "print one JSON object from name to size")
    assert note =~ "data/plants.json" and note =~ "one JSON object"
  end

  @tag :macos
  test "one that fails is written again once, and that's said" do
    me = self()

    again = fn request ->
      send(me, {:asked, request})
      {:ok, "jq '.[0].name' data/plants.json"}
    end

    assert {:ok, "jq '.[0].name' data/plants.json", note} = better("jq '.name' data/plants.json", "the first name", again)
    assert note =~ "its second"
    assert_received {:asked, "the first name" <> rest}
    assert rest =~ "jq '.name' data/plants.json" and rest =~ "Cannot index array"
    refute_received {:asked, _}
  end

  @tag :macos
  test "if the second fails too, or can't be had, the first is given with why it failed" do
    wrote = "jq '.name' data/plants.json"

    for again <- [says("jq '.[' data/plants.json"), says("jq '.x' other.json"), fn _ -> {:error, "no model"} end] do
      assert {:ok, ^wrote, note} = better(wrote, "the first name", again)
      assert note =~ "Cannot index array"
    end
  end

  @tag :macos
  test "a file it made up is said to be wrong" do
    assert {:wrong, :fails, why} = Trial.check("jq length plant.json", "how many plants?", @files)
    assert why =~ "plant.json" and why =~ "data/plants.json"
  end

  @tag :macos
  test "it reaches nothing but the copy" do
    outside = Path.expand("mix.exs")
    assert {:wrong, :fails, _} = Trial.check("jq -n 'include \"mix\"; 1' data/plants.json", "x", @files)
    assert Trial.check("jq -R . #{outside}", "read #{outside}", @files) == :untried
    assert Trial.check("jq -n env.HOME data/plants.json", "x", @files) == :ok
  end

  test "what the file is like isn't taken for what to print" do
    assert Trial.misshapen("[1, 2]", "This file has one JSON object per line. Turn it into a single JSON array") == nil
    assert Trial.misshapen("3", "How many entries are in the JSON array?") == nil
    assert Trial.misshapen("{\"a\":1}\n{\"a\":2}", "Print one JSON object per line") == nil
    assert Trial.misshapen("", "Print the names, one per line") == nil
    assert {:lines, _} = Trial.misshapen("[1, 2]", "Print them, one per line")
  end
end
