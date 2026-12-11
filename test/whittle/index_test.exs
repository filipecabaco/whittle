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
      assert {:ok, %{"name" => name}} = Share.check(text)
      assert name == e["name"]
    end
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
          %{"extra" => true}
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
