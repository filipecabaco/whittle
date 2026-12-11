defmodule Whittle.MakerTest do
  use ExUnit.Case
  alias Whittle.{Kit, Maker, Missed, Models, Share}

  setup do
    dir = Path.join(System.tmp_dir!(), "maker test #{System.unique_integer([:positive])}")
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", dir)

    on_exit(fn ->
      if old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")
      File.rm_rf!(dir)
    end)
  end

  @tests [
    ["recent releases please", "list"],
    ["what shipped lately", "list"],
    ["all the versions", "list"],
    ["releases this month", "list"],
    ["what changed in v3", "notes"],
    ["notes for the newest one", "notes"],
    ["changelog of 1.4", "notes"],
    ["tell me about v2", "notes"],
    ["bake me a cake", "none"],
    ["publish a release", "none"],
    ["who is on call", "none"],
    ["what's the weather", "none"]
  ]

  defp draft(more \\ %{}) do
    Map.merge(
      %{
        "name" => "shipped",
        "kind" => "cli",
        "about" => "releases on GitHub",
        "names" => ["changelog"],
        "words" => ["release", "releases"],
        "commands" => [
          %{"name" => "list", "about" => "releases there have been", "run" => ["gh", "release", "list", "-R", "{slug}"]},
          %{
            "name" => "notes",
            "about" => "what changed in one",
            "target" => "release",
            "run" => ["gh", "release", "view", "{target}", "-R", "{slug}"]
          }
        ],
        "lists" => %{"release" => ["gh", "release", "list", "-R", "{slug}"]},
        "examples" => [["show releases", "list"], ["what is new in v9", "notes"], ["sing", "none"]],
        "tests" => @tests
      },
      more
    )
  end

  defp json(more \\ %{}), do: more |> draft() |> JSON.encode!()

  # A small model that's right about everything but these.
  defp right(wrong \\ %{}) do
    all = Map.new(@tests, fn [a, b] -> {a, b} end) |> Map.merge(wrong)
    fn _, request -> all[request] || "none" end
  end

  # A larger model that says each of these in turn, and what it was asked.
  defp teacher(says) do
    me = self()
    {:ok, left} = Agent.start_link(fn -> says end)

    fn messages ->
      send(me, {:asked, messages})

      Agent.get_and_update(left, fn
        [one] -> {one, [one]}
        [one | rest] -> {one, rest}
      end)
    end
  end

  defp make(says, opts \\ []) do
    opts = Keyword.merge([ask: teacher(says), pick: right(), unsafe: fn -> nil end], opts)
    Maker.make("releases", fn _ -> :ok end, opts)
  end

  defp asked(list \\ []) do
    receive do
      {:asked, m} -> asked(list ++ [m |> Enum.map_join("\n", & &1.content)])
    after
      0 -> list
    end
  end

  test "one that's good is made, but not added" do
    assert {:ok, %{pass: true, passed: 12, of: 12} = made} = make(["Here you go:\n```json\n#{json()}\n```"])
    file = Maker.save(made)
    assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o600
    assert Models.drafts() == []
    refute "shipped" in Enum.map(Models.all(), & &1["name"])
    assert {:ok, [model]} = Share.fetch(file)
    refute Map.has_key?(model, "tests")
    {:ok, _} = Share.add(model)
    assert "shipped" in Enum.map(Kit.all(), & &1["name"])
  end

  test "nothing in it is run while it's scored" do
    bad = put_in(draft(), ["commands", Access.at(0), "run"], ["gh", "release", "list", "-R", "someone/else"])
    pick = right()
    assert {:ok, %{pass: true}} = Maker.check(JSON.encode!(bad), pick: pick)
  end

  test "what's wrong goes back to be put right" do
    key = "ghp_" <> String.duplicate("a1B2", 9)
    unsafe = put_in(draft(), ["commands", Access.at(0), "run"], ["rm", "-rf", "/"])
    assert {:ok, %{pass: true}} = make(["sorry, what?", json(%{"about" => key}), JSON.encode!(unsafe), json()])
    [_, second, third, fourth] = asked()
    assert second =~ "one JSON object"
    assert third =~ "looks like a key"
    assert fourth =~ "can only use"
  end

  test "it gives up, rather than going on" do
    assert {:error, "The larger model couldn't" <> _} = make(["nope"])
    assert length(asked()) == 4
    assert {:error, "It can't be built: too hard"} = make([~s({"cannot": "too hard"})])
    assert {:error, "Stopped to be safe: hot."} = make([json()], unsafe: fn -> "hot" end)
    assert {:error, "The larger model stopped" <> _} = make([json()], ask: fn _ -> raise "gone" end)
  end

  test "the tests can't be made easier after the first time" do
    wrong = %{"what shipped lately" => "notes", "tell me about v2" => "list"}
    easy = Enum.map(1..12, &["easy #{&1}", Enum.at(~w(list notes none), rem(&1, 3))])
    assert {:error, why} = make([json(), json(%{"tests" => easy})], pick: right(wrong))
    assert why =~ "10 of 12"
    [_, second | _] = asked()
    # It's told what's mixed up, but not which, or it'd only learn those.
    [_, told] = String.split(second, "It got 10 of 12")
    assert told =~ "1 meant for list went to notes"
    refute told =~ "shipped lately"
  end

  test "a test can't be an example too" do
    copied = json(%{"examples" => [["Recent releases, please!", "list"], ["x y", "notes"]]})
    assert {:error, "Some tests are in the examples" <> _} = Maker.check(copied)
  end

  test "there must be enough to judge it by" do
    for {tests, why} <- [
          {nil, "needs tests"},
          {Enum.take(@tests, 5), "at least 12"},
          {List.duplicate(["same", "list"], 20), "at least 12"},
          {Enum.reject(@tests, &(List.last(&1) == "none")) ++ Enum.map(1..4, &["n#{&1}", "list"]), "three tests for none"},
          {[["a", "gone"] | @tests], "no command called that"}
        ] do
      assert {:error, said} = Maker.check(json(%{"tests" => tests}))
      assert said =~ why
    end

    no_target = update_in(draft(), ["commands", Access.at(1)], &Map.delete(&1, "target"))
    assert {:error, "The notes command needs a target" <> _} = Maker.check(JSON.encode!(no_target))
  end

  test "offering a change nobody wanted fails it, however good the rest is" do
    commands =
      draft()["commands"] ++ [%{"name" => "start", "about" => "start a workflow", "run" => ["gh", "workflow", "run", "x"]}]

    tests = @tests ++ [["start the build", "start"], ["run the workflow", "start"]]
    json = json(%{"commands" => commands, "tests" => tests})
    start = %{"start the build" => "start", "run the workflow" => "start"}
    assert {:ok, %{pass: true}} = Maker.check(json, pick: right(start))

    assert {:ok, %{pass: false, risky: 1, passed: 13}} =
             Maker.check(json, pick: right(Map.put(start, "publish a release", "start")))
  end

  test "someone's own requests go only to a model on this Mac, and never in examples" do
    Missed.add("hush project releases")
    make([json()])
    assert hd(asked()) =~ "hush project"
    refute Maker.brief("releases") =~ "hush project"
    assert {:error, why} = Maker.check(json(%{"examples" => [["Hush project releases?", "list"]]}))
    assert why =~ "private"
    tests = [["hush project releases", "list"] | @tests]
    assert {:ok, made} = Maker.check(json(%{"tests" => tests}), pick: right(%{"hush project releases" => "list"}))
    assert made.own == {1, 1}
    assert Maker.said(made) =~ "1 of 1 you really asked"
    refute JSON.encode!(Maker.told(made)) =~ "hush project"
  end

  test "no model is used where none's needed" do
    words = %{"list" => "releases shipped versions", "notes" => "changelog changes notes", "none" => "cake weather sing"}
    say = fn name, n -> "#{words[name]} #{n}" end
    examples = for name <- Map.keys(words), n <- ~w(a b c d e), do: [say.(name, n), name]
    tests = for name <- Map.keys(words), n <- ~w(f g h i), do: [say.(name, n), name]

    assert {:ok, %{pass: true, size: "none"} = made} =
             Maker.check(json(%{"examples" => examples, "tests" => tests}), pick: fn _, _ -> flunk("asked") end)

    assert {:ok, model} = made |> Maker.save() |> File.read!() |> Share.check()
    assert model["pick"] == "examples"
  end

  test "a name that's taken is changed" do
    assert {:ok, %{model: %{"name" => "shipped"}}} = make([json(%{"name" => "docker"}), json()])
  end

  test "what's asked for has all it needs" do
    brief = Maker.brief("releases")
    for said <- ["What it's for: releases", "battery", "prs, issues", "docker", "\"tests\"", "cannot"], do: assert(brief =~ said)
  end

  test "the example in the guide is right" do
    text = File.read!(Path.join(Models.priv(), "skills/whittle-model/format.md"))
    json = Regex.run(~r/^    \{.*?^    \}$/ms, text) |> hd()
    assert {:ok, %{"name" => "releases"}} = Share.check(json)
  end

  describe "harnesses that are linked" do
    @writes %{"kind" => "writer", "about" => "x", "instructions" => "x", "tests" => for(n <- 1..12, do: ["do #{n}", "try #{n}"])}
    @base Map.merge(@writes, %{"name" => "base", "harness" => %{"check" => ["react"], "tries" => 0}})
    @forms Map.merge(@writes, %{"name" => "forms", "harness" => %{"like" => "base"}})

    # The linked one only works while the other's harness has it try three times.
    defp score(base) do
      right = [write: fn _ -> {:ok, "```jsx\nx\n```", %{}} end, try: fn _, _ -> :ok end]
      wrong = [write: fn _ -> {:ok, "```jsx\nx\n```", %{}} end, try: fn _, _ -> {:error, "no"} end]
      Maker.check(JSON.encode!(base), right ++ [linked: if(base["harness"]["tries"] == 0, do: right, else: wrong)])
    end

    setup do
      {:ok, made} = score(@base)

      add = fn m ->
        {:ok, m} = Share.check(JSON.encode!(m))
        {:ok, _} = Share.add(m)
      end

      add.(@base)
      Maker.save(made)
      {:ok, made} = score(@forms)
      add.(@forms)
      Maker.save(made)
      :ok
    end

    test "a change to one scores the others with it" do
      assert {:ok, %{pass: true, linked: [%{name: "forms", passed: 12, worse: false}]}} = score(@base)
      assert {:ok, %{pass: false, passed: 12} = made} = score(put_in(@base, ["harness", "tries"], 3))
      assert Maker.said(made) =~ "forms is linked to its harness, and gets 0 of 12"
      assert Maker.told(made).why =~ "worse"
      refute Maker.said(made) =~ "That isn't enough"
    end

    test "whoever's making another is told of them" do
      assert Maker.brief("x") =~ "forms (writer, linked to base)"
      lost = put_in(@forms, ["harness", "like"], "nobody")
      assert {:error, why} = score(lost)
      assert why =~ "no model called that"
    end

    test "one others need stays, and one that's shared needs none" do
      assert {:error, why} = Share.remove("base")
      assert why =~ "forms gets its harness"
      {:ok, text} = Share.export("forms")
      assert JSON.decode!(text)["harness"] == %{"check" => ["react"], "tries" => 0}
      assert {:ok, _} = Share.remove("forms")
      assert {:ok, _} = Share.remove("base")
    end
  end

  describe "models that say something" do
    @sort %{"name" => "sorter", "kind" => "text", "about" => "Sort messages", "instructions" => "Say one word.", "examples" => []}
    defp says(fun), do: [write: fn r -> {:ok, fun.(r), %{}} end]

    test "are scored by what they say" do
      tests = for n <- 1..12, do: ["message #{n}", "bug"]
      draft = JSON.encode!(Map.put(@sort, "tests", tests))
      assert {:ok, %{pass: true, passed: 12}} = Maker.check(draft, says(fn _ -> "Bug." end))
      assert {:ok, %{pass: false, passed: 0} = made} = Maker.check(draft, says(fn _ -> "feature" end))
      assert Maker.said(made) =~ "It said feature"
    end

    test "or by what's in it" do
      test = JSON.encode!(%{has: ["Friday"], not: ["sorry"], most: 4})
      draft = JSON.encode!(Map.merge(@sort, %{"only" => "text", "tests" => for(n <- 1..12, do: ["#{n}", test])}))
      assert {:ok, %{passed: 12}} = Maker.check(draft, says(fn _ -> "It's on friday" end))

      for bad <- ["Monday", "sorry, Friday", "it is on Friday of next week"],
          do: assert({:ok, %{passed: 0}} = Maker.check(draft, says(fn _ -> bad end)))
    end

    test "or by the JSON they give, which needs no lab" do
      tests = for n <- 1..12, do: ["number #{n}", ~s({"n": #{n}})]
      m = Map.merge(@sort, %{"kind" => "writer", "harness" => %{"check" => ["json"]}, "tests" => tests})
      right = says(fn "number " <> n -> ~s({ "n":#{n} }) end)
      assert {:ok, %{passed: 12}} = Maker.check(JSON.encode!(m), right)
      assert {:ok, %{passed: 1}} = Maker.check(JSON.encode!(m), says(fn _ -> ~s({"n":1}) end))
    end

    test "can be any size Whittle knows, and say only what it knows" do
      for {more, ok} <- [
            {%{"size" => "large"}, true},
            {%{"size" => "huge"}, false},
            {%{"only" => "text"}, true},
            {%{"only" => "code"}, false}
          ],
          do: assert(match?({:ok, _}, Share.check(JSON.encode!(Map.merge(@sort, more)))) == ok)
    end
  end
end
