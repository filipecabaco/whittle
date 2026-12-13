defmodule Whittle.Collection do
  @moduledoc """
  A repository of models to share, such as `filipecabaco/whittle-models`:
  `whittle models check DIR` and `whittle models pin DIR`.

      DIR/
        models/NAME/   each a model, as `Whittle.Folder` reads one
        listed.json    models kept in other repositories, listed by `whittle publish`

  It's how that repository's CI checks what's proposed and builds the index
  Whittle reads, with the same checks as `whittle add`, so there's one place
  they're written. Being checked here isn't being trusted: each model is
  checked again, and shown, when it's added.
  """
  alias Whittle.{Connectors, Folder, Index, Share}
  alias Whittle.Reads.Score

  @doc """
  Checks every model in `dir`'s `models/`, as anyone's would be checked, and a
  bit more: no key in any of its text, a folder named as its model, what it says
  it needs to get in, and its tests.json where no model is needed to run it.
  Gives `{:ok, report}` or `{:error, report}`.
  """
  def check(dir) do
    with {:ok, names} <- names(dir) do
      rows = Enum.map(names, &{&1, one(dir, &1)})
      listed = listed(dir, names)
      starter = Enum.reject(Whittle.Setup.starter(), &(&1 in names))

      problems =
        for({name, {:error, why}} <- rows, do: "#{name}: #{why}") ++
          List.wrap(with({:error, why} <- listed, do: why, else: (_ -> nil))) ++
          if(starter == [],
            do: [],
            else: [
              "whittle setup offers #{Enum.join(starter, ", ")}, which isn't here. Keep it, or change Whittle's starter set first."
            ]
          )

      lines =
        for {name, result} <- rows do
          case result do
            {:ok, said} -> "ok    #{String.pad_trailing(name, 16)}#{said}"
            {:error, why} -> "FAIL  #{String.pad_trailing(name, 16)}#{why}"
          end
        end

      count = with({:ok, list} <- listed, do: length(list), else: (_ -> 0))
      report = Enum.join(lines ++ ["", "#{length(names)} models here, #{count} listed from elsewhere."], "\n")

      if problems == [],
        do: {:ok, report <> "\nEvery model passes Whittle's checks."},
        else: {:error, report <> "\n\n" <> Enum.join(problems, "\n")}
    end
  end

  defp names(dir) do
    root = Path.join(dir, "models")

    case File.ls(root) do
      {:ok, all} ->
        case Enum.reject(all, &(&1 in [".DS_Store"] or File.dir?(Path.join(root, &1)))) do
          [] -> {:ok, all |> Enum.filter(&File.dir?(Path.join(root, &1))) |> Enum.sort()}
          odd -> {:error, "models/ has #{Enum.join(odd, ", ")}, and only has folders, one for each model."}
        end

      _ ->
        {:error, "#{dir} has no models/ folder. Each model goes in models/NAME/."}
    end
  end

  defp one(dir, name) do
    with {:ok, files} <- Folder.read(Path.join([dir, "models", name])),
         {:ok, model} <- Share.check(files["model.json"]),
         :ok <- Folder.check(model, files),
         true <- model["name"] == name || {:error, "its model.json is called #{model["name"]}, not #{name}."},
         nil <- keyed(files),
         nil <- access(JSON.decode!(files["model.json"]), model),
         {:ok, tests} <- tested(model, files["tests.json"]) do
      {:ok, Enum.join(["#{model["kind"]}" | List.wrap(tests)], ", ")}
    else
      {:error, why} -> {:error, why}
      why when is_binary(why) -> {:error, why}
    end
  end

  # Anything that looks like a key, in any of its text but its lab's code, as one long line, so there's nowhere to hide it.
  defp keyed(files) do
    Enum.find_value(Enum.sort(files), fn {rel, text} ->
      unless String.starts_with?(rel, "lab/") do
        probe = %{
          "kind" => "text",
          "name" => "probe",
          "about" => "x",
          "examples" => [],
          "instructions" => String.replace(text, ~r/\s/, " ")
        }

        case Share.check(JSON.encode!(probe)) do
          {:ok, _} -> nil
          {:error, _} -> "#{rel} has what looks like a key or password, or hidden characters."
        end
      end
    end)
  end

  # A model that runs commands says how it gets in, and one that uses an account names its connector.
  defp access(raw, model) do
    cond do
      raw["kind"] == "cli" and raw["access"] != Connectors.access(model) ->
        "says its access is #{inspect(raw["access"])}, and it's #{inspect(Connectors.access(model))}."

      raw["connector"] && Connectors.get(raw["connector"]) == nil ->
        "names a connector Whittle doesn't have, #{raw["connector"]}."

      raw["connector"] && raw["key"] ->
        "names a connector and a key. It needs only the connector."

      why = raw["connector"] && Connectors.wrong(model) ->
        why

      true ->
        nil
    end
  end

  # The tests a program can score with no model at all: what the rules alone do, for the clock, jobs and curl,
  # as `whittle train` scores them before the tiny model reads what they can't. That's said, not passed or
  # failed: the rest is the tiny model's, which isn't here. Each must run. Other tests need a model to run.
  defp tested(_, nil), do: {:ok, nil}

  defp tested(model, text) do
    tests = JSON.decode!(text)

    case Score.part(model) do
      nil ->
        {:ok, "#{length(tests)} tests, skipped: they need a model to run"}

      _ ->
        %{"rules" => %{"right" => right}} = Score.run(model, tests, fn _, _ -> {:error, "no model"} end)
        {:ok, "#{right} of #{length(tests)} tests right by rules alone (the rest are the tiny model's)"}
    end
  rescue
    e -> {:error, "its tests.json couldn't be run: #{Exception.message(e) |> String.slice(0, 200)}"}
  end

  # Models in other repositories, each listed as the index has it.
  defp listed(dir, names) do
    case File.read(Path.join(dir, Index.path())) do
      {:error, :enoent} ->
        {:ok, []}

      {:ok, text} ->
        with {:ok, list} <- Index.parse(text) do
          case Enum.filter(list, &(&1["name"] in names)) do
            [] -> {:ok, list}
            both -> {:error, "#{Index.path()} lists #{Enum.map_join(both, ", ", & &1["name"])}, which models/ has too."}
          end
        end
        |> case do
          {:error, why} -> {:error, "#{Index.path()}: #{why}"}
          ok -> ok
        end

      _ ->
        {:error, "Couldn't read #{Index.path()}."}
    end
  end

  @doc """
  The index of `dir`'s models, as Whittle reads it: each in `models/` pinned to
  the last commit that changed its folder, with the SHA-256 of every file, and
  those in `listed.json` as they're listed. Every model is checked first, and
  each listing read back from Git after, so what's listed is what anyone
  downloads. Options:

    * `:repo`, as owner/name, where it's on GitHub. `GITHUB_REPOSITORY`, or Whittle's own, if not said.
    * `:online`, to download each model listed from elsewhere and check it too.
    * `:get`, how `:online` gets an address, for tests.

  Gives `{:ok, index_text, said}` or `{:error, why}`.
  """
  def pin(dir, opts \\ []) do
    repo = opts[:repo] || System.get_env("GITHUB_REPOSITORY") || Index.upstream()
    [owner, _] = String.split(repo, "/")

    with true <-
           repo =~ ~r|\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}\z| ||
             {:error, "Say the repository as owner/name."},
         {:ok, _} <- check(dir),
         {:ok, "false"} <- git(dir, ["rev-parse", "--is-shallow-repository"]) |> shallow(),
         {:ok, names} <- names(dir),
         {:ok, own} <- pinned(dir, names, repo, owner),
         {:ok, others} <- listed(dir, names),
         :ok <- if(opts[:online], do: online(others, opts[:get] || (&Index.download/1)), else: :ok) do
      text = Index.format(%{"format" => Index.version(), "models" => Enum.sort_by(own ++ others, & &1["name"])})

      with {:ok, _} <- Index.parse(text), :ok <- read_back(dir, own) do
        {:ok, text,
         "#{length(own)} models pinned, #{length(others)} listed from elsewhere#{if opts[:online], do: " and checked"}."}
      end
    end
  end

  defp shallow({:ok, "true"}),
    do:
      {:error,
       "This clone has only some of its history, and each model is pinned to the commit that last changed it. Fetch all of it (fetch-depth: 0)."}

  defp shallow(other), do: other

  defp pinned(dir, names, repo, owner) do
    Enum.reduce_while(names, {:ok, []}, fn name, {:ok, acc} ->
      folder = "models/#{name}"

      with {:ok, ""} <- git(dir, ["status", "--porcelain", "--untracked-files=all", "--", folder]),
           {:ok, commit} when commit != "" <- git(dir, ["log", "-1", "--format=%H", "--", folder <> "/"]),
           {:ok, files} <- at(dir, commit, folder),
           {:ok, model} <- Share.check(files["model.json"]),
           :ok <- Folder.check(model, files) do
        {:cont, {:ok, [Index.entry(files["model.json"], repo, commit, "#{folder}/model.json", owner, Folder.extra(files)) | acc]}}
      else
        {:ok, ""} -> {:halt, {:error, "#{folder} has never been committed."}}
        {:ok, _} -> {:halt, {:error, "#{folder} has changes that aren't committed. What's pinned must be what anyone downloads."}}
        {:error, why} -> {:halt, {:error, "#{name}: #{why}"}}
      end
    end)
  end

  # Every file in a folder at a commit, by where it is in there.
  defp at(dir, commit, folder) do
    with {:ok, tree} <- git(dir, ["ls-tree", "-r", "--name-only", commit, folder <> "/"]) do
      Enum.reduce_while(String.split(tree, "\n", trim: true), {:ok, %{}}, fn path, {:ok, acc} ->
        case git(dir, ["show", "#{commit}:#{path}"], raw: true) do
          {:ok, text} -> {:cont, {:ok, Map.put(acc, Path.relative_to(path, folder), text)}}
          error -> {:halt, error}
        end
      end)
    end
  end

  # What each listing says, read again from Git at its commit: every file, and nothing more.
  defp read_back(dir, own) do
    Enum.find_value(own, :ok, fn e ->
      folder = Path.dirname(e["path"])

      case at(dir, e["commit"], folder) do
        {:ok, files} ->
          shas = Map.new(files, fn {rel, text} -> {rel, Index.sha256(text)} end)
          wanted = Map.put(e["files"] || %{}, "model.json", e["sha256"])
          if shas != wanted, do: {:error, "#{e["name"]} isn't what was pinned."}

        error ->
          error
      end
    end)
  end

  defp online(list, download) do
    Enum.find_value(list, :ok, fn e ->
      with {:ok, files} <- download.(e),
           {:ok, model} <- Share.check(files["model.json"]),
           :ok <- Folder.check(model, files),
           true <- model["name"] == e["name"] || {:error, "it's called #{model["name"]} where it's kept."} do
        nil
      else
        {:error, why} -> {:error, "#{e["name"]}, from #{e["repo"]}: #{why}"}
      end
    end)
  end

  # A file's text is taken as Git gives it, with nothing it says about itself mixed in.
  defp git(dir, args, opts \\ []) do
    case System.cmd("git", Share.git(["-C", dir | args]), stderr_to_stdout: !opts[:raw], env: Share.git_env()) do
      {out, 0} -> {:ok, if(opts[:raw], do: out, else: String.trim(out))}
      {out, _} -> {:error, "git #{hd(args)}: #{out |> String.trim() |> String.slice(0, 300)}"}
    end
  rescue
    ErlangError -> {:error, "This needs git."}
  end
end
