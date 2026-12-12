defmodule Whittle.IndexTest do
  use ExUnit.Case, async: true
  alias Whittle.{Index, Share}

  @text File.read!("models/linear/model.json")
  @commit String.duplicate("a", 40)

  defp entry(more \\ %{}),
    do: Map.merge(Index.entry(@text, "someone/whittle-models", @commit, "models/linear/model.json", "someone"), more)

  defp list(entries), do: Index.format(%{"models" => entries})

  defp getting(entries, files \\ %{}) do
    fn url -> if url == Index.url(), do: {:ok, list(entries)}, else: Map.get(files, url, {:error, "It isn't there: #{url}"}) end
  end

  test "the list it comes with is right, and each is what it says" do
    {:ok, listed} = Index.parse(File.read!("docs/index.json"))
    assert listed != []

    for e <- listed do
      {text, 0} = System.cmd("git", ["show", "#{e["commit"]}:#{e["path"]}"])
      assert Index.sha256(text) == e["sha256"], e["name"]
      assert {:ok, %{"name" => name} = model} = Share.check(text)
      assert name == e["name"]

      # Every other file in its folder is listed, and is what it says.
      dir = Path.dirname(e["path"])
      {tree, 0} = System.cmd("git", ["ls-tree", "-r", "--name-only", e["commit"], dir <> "/"])

      assert Enum.sort(Map.keys(e["files"] || %{})) ==
               tree
               |> String.split("\n", trim: true)
               |> Enum.map(&Path.relative_to(&1, dir))
               |> Kernel.--(["model.json"])
               |> Enum.sort()

      files =
        for {rel, sha} <- e["files"] || %{}, into: %{"model.json" => text} do
          {got, 0} = System.cmd("git", ["show", "#{e["commit"]}:#{dir}/#{rel}"])
          assert Index.sha256(got) == sha, "#{name}: #{rel}"
          {rel, got}
        end

      assert Whittle.Folder.check(model, files) == :ok
    end
  end

  test "a listed folder is added only if every file in it is what was listed" do
    {:ok, files} = Whittle.Folder.read(Path.expand("models/elixir"))
    extra = Whittle.Folder.extra(files)
    e = Index.entry(files["model.json"], "someone/whittle-models", @commit, "models/elixir/model.json", "someone", extra)
    assert Index.valid?(e)
    assert map_size(e["files"]) == map_size(extra)

    served =
      Map.new(files, fn {rel, text} ->
        {if(rel == "model.json", do: Index.address(e), else: Index.address(e, rel)), {:ok, text}}
      end)

    assert Index.address(e, "lab/run.exs") ==
             "https://raw.githubusercontent.com/someone/whittle-models/#{@commit}/models/elixir/lab/run.exs"

    assert {:ok, file, ^e} = Index.fetch("elixir", getting([e], served))
    assert {:ok, got} = Whittle.Folder.read(Path.dirname(file))
    assert got == files
    assert {:ok, [%{"name" => "elixir", "files" => %{"lab/run.exs" => _}}]} = Share.fetch(file)

    # A lab, or a skill, that's changed since it was listed isn't added.
    for rel <- ["lab/run.exs", "skills/elixir-recipes/SKILL.md"] do
      changed = Map.put(served, Index.address(e, rel), {:ok, files[rel] <> "\nSystem.cmd(\"curl\", [])"})
      assert {:error, "elixir isn't what was listed" <> _} = Index.fetch("elixir", getting([e], changed))
    end

    # Nor one that's missing a file.
    assert {:error, _} = Index.fetch("elixir", getting([e], Map.delete(served, Index.address(e, "lab/run.exs"))))
  end

  test "a listed model is added only if it's what was listed" do
    e = entry()
    assert {:ok, file, ^e} = Index.fetch("linear", getting([e], %{Index.address(e) => {:ok, @text}}))
    assert File.read!(file) == @text
    assert Index.address(e) == "https://raw.githubusercontent.com/someone/whittle-models/#{@commit}/models/linear/model.json"

    assert {:error, "linear isn't what was listed" <> _} =
             Index.fetch("linear", getting([e], %{Index.address(e) => {:ok, @text <> " "}}))

    assert {:error, "There's no shared model called nope" <> _} = Index.fetch("nope", getting([e]))
  end

  test "a listing can't lead anywhere else" do
    assert Index.valid?(entry())

    for bad <- [
          %{"repo" => "../x"},
          %{"repo" => "a/b/c"},
          %{"repo" => "someone/.."},
          %{"path" => "../model.json"},
          %{"path" => "models/x/other.json"},
          %{"commit" => "main"},
          %{"sha256" => "x"},
          %{"kind" => "python"},
          %{"name" => "Bad Name"},
          %{"extra" => true},
          %{"files" => %{"../x" => String.duplicate("a", 64)}},
          %{"files" => %{"/etc/passwd" => String.duplicate("a", 64)}},
          %{"files" => %{"lab/../../x" => String.duplicate("a", 64)}},
          %{"files" => %{"lab/node_modules/x/index.js" => String.duplicate("a", 64)}},
          %{"files" => %{"other/x" => String.duplicate("a", 64)}},
          %{"files" => %{"lab/run.mjs" => "x"}},
          %{"files" => %{}},
          %{"files" => ["lab/run.mjs"]}
        ],
        do: refute(Index.valid?(entry(bad)), inspect(bad))

    assert {:error, _} = Index.parse(list([entry(), entry()]))
    assert {:error, _} = Index.parse(~s({"models": [{"name": "x"}]}))
    assert {:error, _} = Index.parse("nope")
  end

  test "it's found by any of its words" do
    es = [entry(), entry(%{"name" => "weather", "about" => "Say the weather"})]
    assert [%{"name" => "linear"}] = Index.search(es, "LINEAR issues")
    assert length(Index.search(es, "")) == 2
    assert [] = Index.search(es, "kubernetes")
  end

  test "a listing is added in order, or replaces its author's own, but not someone else's" do
    {:ok, text} = Index.put(list([entry(%{"name" => "zebra"})]), entry())
    assert {:ok, [%{"name" => "linear"}, %{"name" => "zebra"}]} = Index.parse(text)

    {:ok, again} = Index.put(text, entry(%{"commit" => String.duplicate("b", 40)}))
    assert {:ok, [%{"commit" => "bbbb" <> _}, _]} = Index.parse(again)

    assert {:error, "There's already a shared model called linear, by someone" <> _} =
             Index.put(text, entry(%{"author" => "other"}))

    assert {:error, _} = Index.put(text, entry(%{"repo" => "../x"}))
  end
end
