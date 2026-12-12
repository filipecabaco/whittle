defmodule Whittle.PublishTest do
  use ExUnit.Case, async: false
  alias Whittle.{Index, Models, Publish, Share}

  setup do
    {:ok, [model]} = Share.fetch(Path.expand("models/linear/model.json"))
    Share.add(model)
    on_exit(fn -> Share.remove("linear") end)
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
          ["api", "repos/filipecabaco/whittle/git/ref/heads/main" | _] -> {String.duplicate("d", 40), 0}
          ["api", "repos/filipecabaco/whittle/contents/docs/index.json" <> _, "--jq", ".content"] -> {Base.encode64(@index), 0}
          ["api", "repos/filipecabaco/whittle/contents/docs/index.json" <> _, "--jq", ".sha"] -> {"blob1", 0}
          ["pr", "create" | _] -> {"https://github.com/filipecabaco/whittle/pull/1\n", 0}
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

    assert {:ok, "Asked for it to be listed: https://github.com/filipecabaco/whittle/pull/1"} =
             Publish.run("linear", asked, fn _ -> :ok end, gh("someone"))

    all = calls()
    assert ["repo", "fork", "filipecabaco/whittle", "--clone=false"] in all
    put = Enum.find(all, &match?(["api", "-X", "PUT", "repos/someone/whittle-models/contents/models/linear/model.json" | _], &1))
    {:ok, text} = Share.export("linear")
    assert "content=#{Base.encode64(text)}" in put

    index = Enum.find(all, &match?(["api", "-X", "PUT", "repos/someone/whittle/contents/docs/index.json" | _], &1))
    "content=" <> listed = Enum.find(index, &String.starts_with?(&1, "content="))
    assert {:ok, [e]} = listed |> Base.decode64!() |> Index.parse()
    assert %{"name" => "linear", "repo" => "someone/whittle-models", "commit" => "cccc" <> _, "author" => "someone"} = e
    assert e["sha256"] == Index.sha256(text)
    assert "sha=blob1" in index

    assert Enum.any?(
             all,
             &match?(["pr", "create", "--repo", "filipecabaco/whittle", "--head", "someone:list-linear-ccccccc" | _], &1)
           )
  end

  test "a model with a lab goes with all of its folder, and each file is pinned" do
    {:ok, [m]} = Share.fetch(Path.expand("models/elixir"))
    {:ok, _} = Share.add(m, lab: :agreed)
    on_exit(fn -> Share.remove("elixir") end)

    assert {:ok, "Asked for it to be listed" <> _} = Publish.run("elixir", fn _ -> true end, fn _ -> :ok end, gh("someone"))
    all = calls()
    puts = for ["api", "-X", "PUT", "repos/someone/whittle-models/contents/models/elixir/" <> rel | args] <- all, do: {rel, args}
    {:ok, files} = Share.export_files("elixir")
    assert Enum.map(puts, &elem(&1, 0)) == Enum.sort(Map.keys(Whittle.Folder.extra(files))) ++ ["model.json"]
    for {rel, args} <- puts, do: assert("content=#{Base.encode64(files[rel])}" in args)

    index = Enum.find(all, &match?(["api", "-X", "PUT", "repos/someone/whittle/contents/docs/index.json" | _], &1))
    "content=" <> listed = Enum.find(index, &String.starts_with?(&1, "content="))
    assert {:ok, [e]} = listed |> Base.decode64!() |> Index.parse()
    assert e["files"]["lab/run.exs"] == Index.sha256(files["lab/run.exs"])
    assert e["path"] == "models/elixir/model.json"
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
    # The starter set is shared like any model, so its names are taken in the index.
    {:ok, list} = Index.all()
    taken = Index.format(%{"models" => Enum.filter(list, &(&1["name"] == "triage"))})

    listed =
      gh("someone", fn
        ["api", "repos/filipecabaco/whittle/contents/docs/index.json" <> _, "--jq", ".content"] -> {Base.encode64(taken), 0}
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
