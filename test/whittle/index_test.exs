defmodule Whittle.IndexTest do
  use ExUnit.Case, async: false
  alias Whittle.{Index, Share}

  @text File.read!("test/fixtures/models/linear/model.json")
  @commit String.duplicate("a", 40)

  defp entry(more \\ %{}),
    do: Map.merge(Index.entry(@text, "someone/whittle-models", @commit, "models/linear/model.json", "someone"), more)

  defp list(entries), do: Index.format(%{"models" => entries})

  defp getting(entries, files \\ %{}) do
    fn url -> if url == Index.url(), do: {:ok, list(entries)}, else: Map.get(files, url, {:error, "It isn't there: #{url}"}) end
  end

  # The list itself is built, pinned and read back from Git by whittle-models' CI: see Whittle.CollectionTest.
  test "it's read from whittle-models' website, unless WHITTLE_INDEX says somewhere else" do
    assert Index.url() == "https://filipecabaco.github.io/whittle-models/index.json"
    Whittle.TestEnv.put(%{"WHITTLE_INDEX" => "https://example.com/mine.json"})
    assert Index.url() == "https://example.com/mine.json"
  end

  test "while the new list isn't there, the one older Whittles read is, unless another was asked for" do
    old = list([entry(%{"name" => "old-one"})])

    get = fn
      "https://filipecabaco.github.io/whittle-models/index.json" -> {:error, "It isn't there"}
      "https://raw.githubusercontent.com/filipecabaco/whittle/main/docs/index.json" -> {:ok, old}
    end

    assert {:ok, [%{"name" => "old-one"}]} = Index.all(get)

    Whittle.TestEnv.put(%{"WHITTLE_INDEX" => "https://example.com/mine.json"})
    assert {:error, _} = Index.all(fn _ -> {:error, "It isn't there"} end)
  end

  test "a list or a model in a newer format is refused, with what to do" do
    assert {:ok, [_]} = Index.parse(Index.format(%{"format" => 1, "models" => [entry()]}))
    assert {:error, why} = Index.parse(Index.format(%{"format" => 2, "models" => [entry()]}))
    assert why =~ "newer format" and why =~ "install.sh"

    # The list still reads, so it can be searched, but the model isn't added.
    newer = entry(%{"format" => 3})
    assert Index.valid?(newer)
    refute Index.readable?(newer)
    assert {:error, "linear is written for a newer Whittle (format 3)" <> _} = Index.fetch("linear", getting([newer]))

    assert {:error, "linear is written for a newer Whittle (format 3" <> _} =
             @text |> JSON.decode!() |> Map.put("format", 3) |> JSON.encode!() |> Share.check()

    assert {:ok, _} = @text |> JSON.decode!() |> Map.put("format", 1) |> JSON.encode!() |> Share.check()
    assert {:error, _} = @text |> JSON.decode!() |> Map.put("format", "1") |> JSON.encode!() |> Share.check()

    # A first-format model's listing doesn't say so, so older Whittles read it as they always did.
    refute Map.has_key?(entry(), "format")

    assert Index.entry(~s({"name": "x", "about": "x", "kind": "text", "format": 2}), "a/b", @commit, "model.json", "a")["format"] ==
             2
  end

  test "a listing can carry an adapter, kept for later, which this Whittle doesn't use" do
    e = entry(%{"adapter" => %{"files" => %{"adapters.safetensors" => String.duplicate("a", 64)}}})
    assert Index.valid?(e)
    assert {:ok, file, ^e} = Index.fetch("linear", getting([e], %{Index.address(e) => {:ok, @text}}))
    assert File.read!(file) == @text
    refute Index.valid?(entry(%{"adapter" => "https://example.com/x"}))
  end

  test "a listed folder is added only if every file in it is what was listed" do
    {:ok, files} = Whittle.Folder.read(Path.expand("test/fixtures/models/elixir"))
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
