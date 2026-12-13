defmodule Whittle.PublishTest do
  use ExUnit.Case, async: false
  alias Whittle.{Index, Models, Publish, Share}

  setup do
    {:ok, [model]} = Share.fetch(Path.expand("test/fixtures/models/linear/model.json"))
    Share.add(model)
    on_exit(fn -> Share.remove("linear") end)

    # The models published here are someone's own, so the index doesn't have them already.
    get = Application.get_env(:whittle, :index_get)
    {:ok, list} = Index.all(get)
    theirs = Index.format(%{"models" => Enum.reject(list, &(&1["name"] in ["linear", "elixir"]))})
    Application.put_env(:whittle, :index_get, fn url -> if url == Index.url(), do: {:ok, theirs}, else: get.(url) end)
    on_exit(fn -> Application.put_env(:whittle, :index_get, get) end)
    :ok
  end

  @index Index.format(%{"models" => []})

  # gh as it'd answer, noting what it was asked.
  defp gh(login, more \\ fn _ -> nil end) do
    me = self()

    fn args ->
      send(me, {:gh, args})

      more.(args) ||
        case args do
          ["api", "user" | _] -> {login <> "\n", 0}
          ["repo", "view", "someone/whittle-models" | _] -> {"PUBLIC\n", 0}
          ["repo", "view" | _] -> {"", 1}
          ["api", "repos/someone/whittle-models/contents/" <> _, "--jq", ".sha"] -> {"Not Found", 1}
          ["api", "-X", "PUT", "repos/someone/whittle-models/contents/" <> _ | _] -> {String.duplicate("c", 40), 0}
          ["api", "repos/filipecabaco/whittle-models/git/ref/heads/main" | _] -> {String.duplicate("d", 40), 0}
          ["api", "repos/filipecabaco/whittle-models/contents/listed.json" <> _, "--jq", ".content"] -> {Base.encode64(@index), 0}
          ["api", "repos/filipecabaco/whittle-models/contents/listed.json" <> _, "--jq", ".sha"] -> {"blob1", 0}
          ["pr", "create" | _] -> {"https://github.com/filipecabaco/whittle-models/pull/1\n", 0}
          _ -> {"", 0}
        end
    end
  end

  defp calls(acc \\ []) do
    receive do
      {:gh, args} -> calls([args | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  test "it's put in their repository, pinned there, and a pull request asks for it to be listed" do
    asked = fn _ -> true end

    assert {:ok, "Asked for it to be listed: https://github.com/filipecabaco/whittle-models/pull/1"} =
             Publish.run("linear", asked, fn _ -> :ok end, gh("someone"))

    all = calls()
    assert ["repo", "fork", "filipecabaco/whittle-models", "--clone=false", "--fork-name", "whittle-models-index"] in all
    put = Enum.find(all, &match?(["api", "-X", "PUT", "repos/someone/whittle-models/contents/models/linear/model.json" | _], &1))
    {:ok, text} = Share.export("linear")
    assert "content=#{Base.encode64(text)}" in put

    index = Enum.find(all, &match?(["api", "-X", "PUT", "repos/someone/whittle-models-index/contents/listed.json" | _], &1))
    "content=" <> listed = Enum.find(index, &String.starts_with?(&1, "content="))
    assert {:ok, [e]} = listed |> Base.decode64!() |> Index.parse()
    assert %{"name" => "linear", "repo" => "someone/whittle-models", "commit" => "cccc" <> _, "author" => "someone"} = e
    assert e["sha256"] == Index.sha256(text)
    assert "sha=blob1" in index

    assert Enum.any?(
             all,
             &match?(["pr", "create", "--repo", "filipecabaco/whittle-models", "--head", "someone:list-linear-ccccccc" | _], &1)
           )
  end

  test "a model with a lab goes with all of its folder, and each file is pinned" do
    {:ok, [m]} = Share.fetch(Path.expand("test/fixtures/models/elixir"))
    {:ok, _} = Share.add(m, lab: :agreed)
    on_exit(fn -> Share.remove("elixir") end)

    assert {:ok, "Asked for it to be listed" <> _} = Publish.run("elixir", fn _ -> true end, fn _ -> :ok end, gh("someone"))
    all = calls()
    puts = for ["api", "-X", "PUT", "repos/someone/whittle-models/contents/models/elixir/" <> rel | args] <- all, do: {rel, args}
    {:ok, files} = Share.export_files("elixir")
    assert Enum.map(puts, &elem(&1, 0)) == Enum.sort(Map.keys(Whittle.Folder.extra(files))) ++ ["model.json"]
    for {rel, args} <- puts, do: assert("content=#{Base.encode64(files[rel])}" in args)

    index = Enum.find(all, &match?(["api", "-X", "PUT", "repos/someone/whittle-models-index/contents/listed.json" | _], &1))
    "content=" <> listed = Enum.find(index, &String.starts_with?(&1, "content="))
    assert {:ok, [e]} = listed |> Base.decode64!() |> Index.parse()
    assert e["files"]["lab/run.exs"] == Index.sha256(files["lab/run.exs"])
    assert e["path"] == "models/elixir/model.json"
  end

  test "whoever keeps the shared models puts it in them, and their CI lists it, with no pull request" do
    owner =
      gh("filipecabaco", fn
        ["repo", "view", "filipecabaco/whittle-models" | _] -> {"PUBLIC\n", 0}
        ["api", "repos/filipecabaco/whittle-models/contents/" <> _, "--jq", ".sha"] -> {"Not Found", 1}
        ["api", "-X", "PUT", "repos/filipecabaco/whittle-models/contents/" <> _ | _] -> {String.duplicate("e", 40), 0}
        _ -> nil
      end)

    assert {:ok, "It's in the shared models themselves" <> _} = Publish.run("linear", fn _ -> true end, fn _ -> :ok end, owner)
    all = calls()

    assert Enum.any?(
             all,
             &match?(["api", "-X", "PUT", "repos/filipecabaco/whittle-models/contents/models/linear/model.json" | _], &1)
           )

    refute Enum.any?(all, &match?(["pr" | _], &1))
    refute Enum.any?(all, &match?(["repo", "fork" | _], &1))
  end

  test "nothing's done without a yes" do
    assert {:error, "Nothing was published."} = Publish.run("linear", fn _ -> false end, fn _ -> :ok end, gh("someone"))
    refute Enum.any?(calls(), &match?(["api", "-X", "PUT" | _], &1))

    # Published, but not listed.
    yes_once = fn q -> not String.starts_with?(q, "Open a pull request") end
    assert {:ok, "Published, and not listed."} = Publish.run("linear", yes_once, fn _ -> :ok end, gh("someone"))
    refute Enum.any?(calls(), &match?(["pr" | _], &1))
  end

  test "a repository that's missing is made only if they agree, and must be public" do
    missing =
      gh("someone", fn
        ["repo", "view", "someone/whittle-models" | _] -> {"", 1}
        _ -> nil
      end)

    assert {:error, "Nothing was published."} =
             Publish.run("linear", fn q -> not (q =~ "Make a public") end, fn _ -> :ok end, missing)

    refute Enum.any?(calls(), &match?(["repo", "create" | _], &1))

    private =
      gh("someone", fn
        ["repo", "view", "someone/whittle-models" | _] -> {"PRIVATE", 0}
        _ -> nil
      end)

    assert {:error, "someone/whittle-models isn't public" <> _} =
             Publish.run("linear", fn _ -> true end, fn _ -> :ok end, private)
  end

  test "one that's listed by someone else, or a draft, can't be published, and gh must be signed in" do
    # The starter set is shared like any model, so its names are taken in the index, whether or not
    # listed.json has them.
    {:ok, list} = Index.all()
    taken = Index.format(%{"models" => Enum.filter(list, &(&1["name"] == "triage"))})

    listed =
      gh("someone", fn
        ["api", "repos/filipecabaco/whittle-models/contents/listed.json" <> _, "--jq", ".content"] -> {Base.encode64(taken), 0}
        _ -> nil
      end)

    assert {:error, "There's already a shared model called triage, by filipecabaco" <> _} =
             Publish.run("triage", fn _ -> true end, fn _ -> :ok end, listed)

    assert {:error, "gh isn't signed in" <> _} =
             Publish.run(
               "linear",
               fn _ -> true end,
               fn _ -> :ok end,
               gh("x", fn
                 ["api", "user" | _] -> {"", 1}
                 _ -> nil
               end)
             )

    assert Models.home() =~ "whittle_test"
  end
end
