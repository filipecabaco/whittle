defmodule Whittle.SkillsTest do
  use ExUnit.Case
  alias Whittle.{Harness, Maker, Share, Skills, Writer}

  @skill """
  ---
  name: borrow
  ---
  # Borrowing
  Prefer a reference over a clone, unless the value has to be owned by whoever is being given it.

  ```rust
  # not a heading
  let a = &b;
  ```
  ## Errors
  Return a Result from anything that can fail, and use the question mark to pass errors up to the caller.
  ### ❌ Bad cases
  Clone everything, all the time, and never think about who owns it, as that is the easiest way to do it.
  ## Short
  Too short.
  """

  setup do
    home = Path.join(System.tmp_dir!(), "whittle-skills-#{System.unique_integer([:positive])}")
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", home)

    on_exit(fn ->
      File.rm_rf!(home)
      if old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")
    end)

    from = Path.join(home, "from/borrow")
    File.mkdir_p!(from)
    File.write!(Path.join(from, "SKILL.md"), @skill)
    File.write!(Path.join(from, "README.md"), "# For people\n" <> String.duplicate("words ", 40))
    File.write!(Path.join(from, "run.sh"), "echo no")
    %{from: from}
  end

  test "only its words are copied, and only its sections used", %{from: from} do
    assert {:ok, said} = Skills.add(from)
    assert said =~ "2 sections"
    assert "borrow" in Skills.names()
    refute File.exists?(Path.join(Skills.dir(), "borrow/run.sh"))
    assert [%{"title" => "Borrowing", "text" => a}, %{"title" => "Errors"}] = Skills.notes(["borrow"])
    assert a =~ "# not a heading"
    assert Skills.missing(["borrow", "nope"]) == ["nope"]
    assert {:ok, _} = Skills.remove("borrow")
    refute "borrow" in Skills.names()
  end

  test "what isn't a skill isn't added" do
    assert {:error, _} = Skills.add("../../etc")
    assert {:error, _} = Skills.add("no-such-skill-anywhere")
    assert Skills.notes(["../from/borrow"]) == []
    assert {:error, _} = Skills.remove("../from")
  end

  test "Whittle's own recipes are whole, short and listed" do
    for skill <- ~w(elixir-recipes rust-recipes) do
      dir = Path.join([Whittle.Models.priv(), "recipes", skill])
      files = Path.wildcard(Path.join(dir, "*.md")) -- [Path.join(dir, "SKILL.md")]
      index = File.read!(Path.join(dir, "SKILL.md"))
      # One to a file, and none cut short.
      notes = Skills.notes([skill])
      assert length(notes) == length(files)

      for file <- files do
        [title, text] = file |> File.read!() |> String.split("\n", parts: 2)
        assert index =~ "[#{String.trim_leading(title, "# ")}](#{Path.basename(file)})"
        assert {file, true} == {file, Enum.any?(notes, &(&1["text"] == String.trim(text)))}
      end

      assert {:error, _} = Skills.remove(skill)
    end

    for n <- Skills.notes(["elixir-recipes"]),
        [_, code] <- Regex.scan(~r/```elixir\n(.*?)```/s, n["text"]),
        do: Code.string_to_quoted!(code)

    suited = fn skill, ask -> [skill] |> Skills.notes() |> Writer.suited(ask) |> Enum.map(& &1["title"]) end
    assert ["A protocol" <> _] = suited.("elixir-recipes", "a protocol Sound, and structs that implement it")
    assert ["A trait" <> _] = suited.("rust-recipes", "a trait Sound, and structs that implement it")
  end

  if File.exists?(Path.expand("~/.whittle/labs/rust/ready")) do
    @tag timeout: 120_000
    test "the Rust ones compile" do
      System.put_env("WHITTLE_HOME", Path.expand("~/.whittle"))

      for n <- Skills.notes(["rust-recipes"]),
          [_, code] <- Regex.scan(~r/```rust\n(.*?)```/s, n["text"]),
          do: assert({n["title"], Whittle.Lab.check("rust", code)} == {n["title"], :ok})
    end
  end

  test "a long section ends at a paragraph, outside any code" do
    long = "# T\n" <> String.duplicate("A paragraph of words.\n\n", 50) <> "```\n" <> String.duplicate("x\n\n", 900) <> "```\n"
    assert [%{"text" => text}] = Skills.sections(long)
    assert String.length(text) <= 1800
    assert rem(length(String.split(text, "```")), 2) == 1
  end

  test "a model's told what suits the request, then what suits its mistake", %{from: from} do
    Skills.add(from)
    m = %{"name" => "r", "kind" => "writer", "instructions" => "Write Rust.", "harness" => %{"skills" => ["borrow"]}}
    me = self()

    ask = fn input, _ ->
      send(me, input)
      {:ok, "x"}
    end

    check = fn _, _, _ -> {:error, "borrow of moved value, use a reference or a clone"} end
    Writer.say(nil, m, "pass errors up to the caller as a Result", ask: ask, check: check)
    assert_received "pass errors up" <> _
    assert_received again
    assert again =~ "This may help" and again =~ "Prefer a reference"

    assert Writer.fields(m, "pass errors up to the caller as a Result", Skills.notes(["borrow"])).instructions =~
             "Return a Result"

    assert Harness.said(Harness.of(m)) =~ "Skills: borrow"
    assert Harness.said(Harness.of(put_in(m, ["harness", "skills"], ["gone"]))) =~ "whittle skill add gone"
  end

  test "a shared model can only name one" do
    m = %{"name" => "r", "kind" => "writer", "about" => "x", "instructions" => "x"}
    check = fn s -> Share.check(JSON.encode!(Map.put(m, "harness", %{"skills" => s}))) end
    assert {:ok, %{"harness" => %{"skills" => ["a-b"]}}} = check.(["a-b"])
    for bad <- [["../x"], ["/etc"], "a", ~w(a b c d), [1]], do: assert({:error, _} = check.(bad))
    assert Harness.wrong(%{"skills" => ["a"]}, "cli") =~ "only picks"
  end

  test "it's scored without them too", %{from: from} do
    Skills.add(from)
    tests = for n <- 1..12, do: ["do #{n}", "t"]
    m = %{"name" => "r", "kind" => "writer", "about" => "x", "instructions" => "x", "tests" => tests}
    m = JSON.encode!(Map.put(m, "harness", %{"check" => ["rust"], "skills" => ["borrow"]}))
    right = [write: fn _ -> {:ok, "```\nx\n```", %{}} end, try: fn _, _ -> :ok end]
    wrong = [write: right[:write], try: fn _, _ -> {:error, "no"} end]
    assert {:ok, made} = Maker.check(m, right ++ [without: wrong])
    assert Maker.said(made) =~ "12 of 12, and 0 without, so they help"
    assert {:ok, made} = Maker.check(m, right)
    assert Maker.told(made).skills =~ "leave them out"
  end
end
