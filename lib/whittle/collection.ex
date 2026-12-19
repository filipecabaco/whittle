defmodule Whittle.Collection do
  @moduledoc """
  A repository of models to share, such as `filipecabaco/whittle-models`:
  `whittle models check DIR` and `whittle models pin DIR`.

      DIR/
        models/NAME/   each a model, as `Whittle.Folder` reads one
        listed.json    models kept in other repositories, listed by `whittle publish`
        adapters/      the pins of adapters shared with them, as `whittle models adapter` writes
                       them: NAME.json for a model's reader, orchestrator.json for the orchestrator
        large/         recipes for large models, NAME.json each (see `Whittle.Large.Recipe`)
        evals/         eval suites, NAME.json each (see `Whittle.Eval.Added`)

  It's how that repository's CI checks what's proposed and builds the index
  Whittle reads, with the same checks as `whittle add`, so there's one place
  they're written. Being checked here isn't being trusted: each model is
  checked again, and shown, when it's added.

  An adapter is weights, kept in a GitHub release, not in Git: its pin says
  where, its SHA-256 and size, and what it fits (see `Whittle.Shared`). One
  that no longer fits its model, as the model's reader changed since it was
  taught, or the orchestrator's, as the starter set's specialists did, is
  said, and left out of the index, until it's taught again.
  """
  alias Whittle.{Connectors, Folder, Index, Models, Share, Shared}
  alias Whittle.Orchestrator.Teach
  alias Whittle.Reads.{Adapter, Score}

  @doc """
  Checks every model in `dir`'s `models/`, as anyone's would be checked, and a
  bit more: no key in any of its text, a folder named as its model, what it says
  it needs to get in, and its tests.json where no model is needed to run it.
  And every adapter's pin in `adapters/`. Gives `{:ok, report}` or `{:error, report}`.
  """
  def check(dir) do
    with {:ok, names} <- names(dir) do
      rows = Enum.map(names, &{&1, one(dir, &1)})
      listed = listed(dir, names)
      starter = Enum.reject(Whittle.Setup.starter(), &(&1 in names))
      adapters = adapters(dir, names)
      large = large(dir)
      evals = evals(dir)

      problems =
        for({name, {:error, why}} <- rows, do: "#{name}: #{why}") ++
          List.wrap(with({:error, why} <- listed, do: why, else: (_ -> nil))) ++
          if(starter == [],
            do: [],
            else: [
              "whittle setup offers #{Enum.join(starter, ", ")}, which isn't here. Keep it, or change Whittle's starter set first."
            ]
          ) ++ adapters.problems ++ large.problems ++ evals.problems

      lines =
        for {name, result} <- rows do
          case result do
            {:ok, said} -> "ok    #{String.pad_trailing(name, 16)}#{said}"
            {:error, why} -> "FAIL  #{String.pad_trailing(name, 16)}#{why}"
          end
        end

      count = with({:ok, list} <- listed, do: length(list), else: (_ -> 0))

      report =
        Enum.join(
          lines ++
            if(adapters.lines == [], do: [], else: ["", "Adapters" | adapters.lines]) ++
            if(large.lines == [], do: [], else: ["", "Large models" | large.lines]) ++
            if(evals.lines == [], do: [], else: ["", "Eval suites" | evals.lines]) ++
            ["", "#{length(names)} models here, #{count} listed from elsewhere."],
          "\n"
        )

      if problems == [],
        do: {:ok, report <> "\nEvery model passes Whittle's checks."},
        else: {:error, report <> "\n\n" <> Enum.join(problems, "\n")}
    end
  end

  @doc """
  The recipes in `dir`'s `large/`, each checked as Whittle checks it, and named
  as its file is: `%{recipes: [recipe], lines, problems}`.
  """
  def large(dir) do
    root = Path.join(dir, "large")

    files =
      case File.ls(root) do
        {:ok, all} -> Enum.sort(all -- [".DS_Store", "README.md"])
        _ -> []
      end

    results =
      for f <- files do
        name = Path.rootname(f)

        result =
          with true <- Path.extname(f) == ".json" || {:error, "isn't a recipe, as NAME.json"},
               {:ok, text} <- File.read(Path.join(root, f)) |> readable(),
               {:ok, r} <- Whittle.Large.Recipe.parse(text),
               true <- r["name"] == name || {:error, "is called #{r["name"]}, not #{name}."} do
            {:ok, r}
          end

        {name, result}
      end

    %{
      recipes: for({_, {:ok, r}} <- results, do: r),
      lines:
        for {name, result} <- results do
          case result do
            {:ok, r} ->
              "ok    #{String.pad_trailing(name, 16)}#{r["title"]}, #{Whittle.Large.Recipe.size(Whittle.Large.Recipe.bytes(r))}"

            {:error, why} ->
              "FAIL  #{String.pad_trailing(name, 16)}#{why}"
          end
        end,
      problems: for({name, {:error, why}} <- results, do: "large/#{name}: #{why}")
    }
  end

  @doc """
  The eval suites in `dir`'s `evals/`, each checked with the checks that need
  no model, as `whittle eval add` checks one (`Whittle.Eval.Added.checks/3`),
  and named as its file is: `%{suites: [{name, text}], lines, problems}`.
  """
  def evals(dir) do
    root = Path.join(dir, "evals")

    files =
      case File.ls(root) do
        {:ok, all} -> Enum.sort(all -- [".DS_Store", "README.md"])
        _ -> []
      end

    results =
      for f <- files do
        name = Path.rootname(f)

        result =
          with true <- Path.extname(f) == ".json" || {:error, "isn't a suite, as NAME.json"},
               {:ok, text} <- File.read(Path.join(root, f)) |> readable(),
               %{problems: []} = c <- Whittle.Eval.Added.checks(text, name, true) do
            {:ok, text, c}
          else
            %{problems: problems} ->
              {:error, Enum.map_join(problems, " ", &if(&1.case, do: "#{&1.case}: #{&1.why}", else: &1.why))}

            error ->
              error
          end

        {name, result}
      end

    %{
      suites: for({name, {:ok, text, _}} <- results, do: {name, text}),
      lines:
        for {name, result} <- results do
          case result do
            {:ok, _, c} -> "ok    #{String.pad_trailing(name, 16)}#{length(c.suite["cases"])} cases: #{c.suite["about"]}"
            {:error, why} -> "FAIL  #{String.pad_trailing(name, 16)}#{why}"
          end
        end,
      problems: for({name, {:error, why}} <- results, do: "evals/#{name}: #{why}")
    }
  end

  defp readable({:ok, text}) when byte_size(text) < 64_000, do: {:ok, text}
  defp readable(_), do: {:error, "couldn't be read"}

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

  # The tests a program can score with no model at all: what the rules alone do, for the clock, jobs, curl and calc,
  # as `whittle train` scores them before the tiny model reads what they can't. That's said, not passed or
  # failed: the rest is the tiny model's, which isn't here. Each must run. Other tests need a model to run.
  defp tested(_, nil), do: {:ok, nil}

  defp tested(model, text) do
    tests = JSON.decode!(text)

    case Score.part(model) do
      nil ->
        if Whittle.Kit.Score.part?(model) do
          if why = Whittle.Kit.Score.wrong(model, tests) do
            {:error, why}
          else
            %{"right" => right} = Whittle.Kit.Score.by_examples(model, tests)
            {:ok, "#{right} of #{length(tests)} tests right by its examples alone (the rest are a small model's)"}
          end
        else
          {:ok, "#{length(tests)} tests, skipped: they need a model to run"}
        end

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
    * `:online`, to download each model listed from elsewhere and check it too,
      and each adapter pinned, checking its size and SHA-256.
    * `:get`, how `:online` gets an address, for tests, and `:download`, how it
      gets an adapter's file.

  Each adapter in `adapters/` that fits its model as it is goes in its
  listing, as `"adapter"`, and the orchestrator's, if it fits the starter set,
  at the top, as `"orchestrator"`, each recipe in `large/`, as `"large"`, and
  each suite in `evals/`, as `"evals"`, pinned to the last commit that changed it. Gives `{:ok, index_text, said}` or `{:error, why}`.
  """
  def pin(dir, opts \\ []) do
    with {:ok, lists, said} <- pin_all(dir, opts), do: {:ok, lists["mac"], said}
  end

  @doc """
  As `pin/2`, with each device's own list: `{:ok, %{"mac" => text, "iphone" => text}, said}`.
  A model goes in the list of each device its `"devices"` names (a Mac's, if it names none),
  and one listed from elsewhere in a Mac's. See `Whittle.Device`.
  """
  def pin_all(dir, opts \\ []) do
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
         {:ok, ""} <-
           git(dir, ["status", "--porcelain", "--untracked-files=all", "--", "adapters"]) |> committed("adapters/"),
         {:ok, ""} <- git(dir, ["status", "--porcelain", "--untracked-files=all", "--", "large"]) |> committed("large/"),
         {:ok, ""} <- git(dir, ["status", "--porcelain", "--untracked-files=all", "--", "evals"]) |> committed("evals/"),
         {:ok, evals} <- pinned_evals(dir, evals(dir).suites, repo, owner),
         adapters = adapters(dir, names),
         large = large(dir).recipes,
         :ok <- if(opts[:online], do: online(others, opts[:get] || (&Index.download/1)), else: :ok),
         :ok <- if(opts[:online], do: online_adapters(adapters, opts[:download] || (&Shared.download/1)), else: :ok) do
      own =
        Enum.map(own, fn {e, devices} ->
          {if(pin = adapters.models[e["name"]], do: Map.put(e, "adapter", pin), else: e), devices}
        end)

      lists =
        Map.new(Whittle.Device.all(), fn device ->
          mine = for {e, devices} <- own, device in devices, do: e
          models = if device == "mac", do: mine ++ others, else: mine

          {device,
           %{"format" => Index.version(), "models" => Enum.sort_by(models, & &1["name"])}
           |> then(
             &if(device == "mac" and adapters.orchestrator, do: Map.put(&1, "orchestrator", adapters.orchestrator), else: &1)
           )
           |> then(&if(device == "mac" and large != [], do: Map.put(&1, "large", large), else: &1))
           |> then(&if(device == "mac" and evals != [], do: Map.put(&1, "evals", evals), else: &1))
           |> Index.format()}
        end)

      own = Enum.map(own, &elem(&1, 0))
      phones = Enum.count(Index.parse(lists["iphone"]) |> elem(1))

      with {:ok, _} <- Index.parse(lists["mac"]), {:ok, _} <- Index.parse(lists["iphone"]), :ok <- read_back(dir, own) do
        {:ok, lists,
         "#{length(own)} models pinned#{if phones > 0, do: ", #{phones} of them for an iPhone"}, #{length(others)} listed from elsewhere#{if opts[:online], do: " and checked"}." <>
           if(adapters.count == 0,
             do: "",
             else: " #{adapters.count} adapters#{if opts[:online], do: " downloaded and checked", else: " pinned"}."
           ) <>
           if(large == [],
             do: "",
             else: " #{length(large)} large #{if length(large) == 1, do: "model", else: "models"} to install from a recipe."
           ) <>
           if(evals == [], do: "", else: " #{length(evals)} eval #{if length(evals) == 1, do: "suite", else: "suites"}.")}
      end
    end
  end

  defp committed({:ok, ""}, _), do: {:ok, ""}
  defp committed({:ok, _}, what), do: {:error, "#{what} has changes that aren't committed. What's pinned must be what's in Git."}
  defp committed(error, _), do: error

  @doc """
  The adapters pinned in `dir`'s `adapters/`, each checked: `%{models: %{name
  => pin}, orchestrator: pin or nil, count, lines, problems}`. Only those that
  fit their model, or the starter set, as they are, are in `models` and
  `orchestrator`; the rest are said in `lines`. A pin that's wrong, or for a
  model that isn't here, is a problem.
  """
  def adapters(dir, names) do
    root = Path.join(dir, "adapters")

    files =
      case File.ls(root) do
        {:ok, all} -> Enum.sort(all -- [".DS_Store", "README.md"])
        _ -> []
      end

    results = for f <- files, f != "orchestrator.json", do: {f, model_adapter(dir, root, f, names)}
    models = for {_, {:ok, name, pin, _}} <- results, into: %{}, do: {name, pin}
    orchestrator = if "orchestrator.json" in files, do: orchestrator_adapter(dir, root, models)

    all = results ++ if(orchestrator, do: [{"orchestrator.json", orchestrator}], else: [])

    %{
      models: models,
      orchestrator: with({:ok, _, pin, _} <- orchestrator, do: pin, else: (_ -> nil)),
      count: Enum.count(all, &match?({_, {:ok, _, _, _}}, &1)),
      lines:
        for {f, r} <- all do
          case r do
            {:ok, name, _, said} ->
              "ok    #{String.pad_trailing(name, 16)}#{said}"

            {:stale, name, why} ->
              "left  #{String.pad_trailing(name, 16)}#{why}, so it's left out of the index until it's taught again"

            {:error, why} ->
              "FAIL  #{String.pad_trailing(Path.rootname(f), 16)}#{why}"
          end
        end,
      problems: for({f, {:error, why}} <- all, do: "adapters/#{f}: #{why}")
    }
  end

  defp model_adapter(dir, root, file, names) do
    name = Path.rootname(file)

    with true <- (Path.extname(file) == ".json" and name in names) || {:error, "isn't named for a model in models/, as NAME.json"},
         {:ok, pin} <- pin_file(root, file),
         nil <- Shared.wrong(pin, :model) |> as_error(),
         {:ok, model} <- model_at(dir, name) do
      case Shared.fits(pin, model) do
        :ok -> {:ok, name, pin, scored(pin)}
        {:error, why} -> {:stale, name, why}
      end
    end
  end

  defp orchestrator_adapter(dir, root, models) do
    with {:ok, pin} <- pin_file(root, "orchestrator.json"),
         nil <- Shared.wrong(pin, :orchestrator) |> as_error() do
      cond do
        pin["base"] != Models.base(%{"size" => "medium"}) ->
          {:error, "is for #{pin["base"]}, and the orchestrator is the medium model, #{Models.base(%{"size" => "medium"})}"}

        (fits = starter_fingerprint(dir, models)) != pin["fits"] ->
          {:stale, "orchestrator", "it was taught for specialists #{pin["fits"]}, and the starter set's are #{fits} now"}

        true ->
          {:ok, "orchestrator", pin, scored(pin)}
      end
    end
  end

  defp as_error(nil), do: nil
  defp as_error(why), do: {:error, "its pin #{why}"}

  defp pin_file(root, file) do
    case File.read(Path.join(root, file)) do
      {:ok, text} when byte_size(text) < 64_000 ->
        case JSON.decode(text) do
          {:ok, %{} = pin} -> {:ok, pin}
          _ -> {:error, "isn't a JSON object"}
        end

      _ ->
        {:error, "couldn't be read"}
    end
  end

  defp model_at(dir, name) do
    with {:ok, text} <- File.read(Path.join([dir, "models", name, "model.json"])), {:ok, model} <- Share.check(text) do
      {:ok, model}
    else
      _ -> {:error, "its model couldn't be read"}
    end
  end

  defp scored(%{"score" => %{"after" => a, "tests" => n}} = pin),
    do: "reader, trained #{pin["trained"]}: #{a["right"]} of #{n} right with it, #{mb(pin)}"

  defp scored(%{"score" => %{"routing" => r, "compound" => c}} = pin),
    do:
      "orchestrator, trained #{pin["trained"]} for #{length(pin["specialists"])} specialists: #{r["trained"]["right"]} of #{r["trained"]["of"]} routed right, #{c["trained"]["right"]} of #{c["trained"]["of"]} compound, #{mb(pin)}"

  defp mb(pin), do: "#{Float.round(Enum.sum(Enum.map(Shared.files(), &pin["files"][&1]["size"])) / 1_000_000, 1)} MB"

  @doc """
  The orchestrator's fingerprint for the starter set as `dir` has it, as a Mac
  that ran `whittle setup` would have it: each model added, and each with its
  shared adapter in `pins`, so its reader's on. It's worked out in a Whittle
  folder of its own, which is removed after.
  """
  def starter_fingerprint(dir, pins) do
    home = Path.join(System.tmp_dir!(), "whittle_starter_#{System.unique_integer([:positive])}")
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", home)

    try do
      for name <- Whittle.Setup.starter(), File.dir?(Path.join([dir, "models", name])) do
        {:ok, [m]} = Share.fetch(Path.join([dir, "models", name]) <> "/")
        {:ok, _} = Share.add(m, lab: :agreed, run: fn _, _, _ -> {"", 0} end, npm: fn _ -> {:ok, "npm"} end)
      end

      # Only what says it's there: the weights aren't needed to say which specialists there are.
      for {name, pin} <- pins, {:ok, m} <- [Models.find(name)], to <- [Adapter.shared_path(m)], is_binary(to) do
        File.mkdir_p!(to)
        for f <- Shared.files(), do: File.write!(Path.join(to, f), "")
        Adapter.save_meta(to, %{"shared" => true, "on" => true, "base" => pin["base"], "score" => pin["score"]})
      end

      Teach.fingerprint()
    after
      if old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")
      File.rm_rf(home)
    end
  end

  # Each adapter pinned, downloaded as Whittle would, and checked.
  defp online_adapters(adapters, download) do
    pins = Enum.sort(adapters.models) ++ if(adapters.orchestrator, do: [{"orchestrator", adapters.orchestrator}], else: [])

    Enum.find_value(pins, :ok, fn {name, pin} ->
      case Shared.downloaded(pin, download) do
        :ok -> nil
        {:error, why} -> {:error, "adapters/#{name}.json: #{why}"}
      end
    end)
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
        e = Index.entry(files["model.json"], repo, commit, "#{folder}/model.json", owner, Folder.extra(files))
        {:cont, {:ok, [{e, Whittle.Device.of(JSON.decode!(files["model.json"]))} | acc]}}
      else
        {:ok, ""} -> {:halt, {:error, "#{folder} has never been committed."}}
        {:ok, _} -> {:halt, {:error, "#{folder} has changes that aren't committed. What's pinned must be what anyone downloads."}}
        {:error, why} -> {:halt, {:error, "#{name}: #{why}"}}
      end
    end)
  end

  # Each suite, pinned to the last commit that changed it, as Git has it there, and checked again.
  defp pinned_evals(dir, suites, repo, owner) do
    Enum.reduce_while(suites, {:ok, []}, fn {name, _}, {:ok, acc} ->
      path = "evals/#{name}.json"

      with {:ok, commit} when commit != "" <- git(dir, ["log", "-1", "--format=%H", "--", path]),
           {:ok, text} <- git(dir, ["show", "#{commit}:#{path}"], raw: true),
           %{problems: []} <- Whittle.Eval.Added.checks(text, name, true) do
        {:cont, {:ok, acc ++ [Index.eval_entry(text, name, repo, commit, owner)]}}
      else
        {:ok, ""} -> {:halt, {:error, "#{path} has never been committed."}}
        %{problems: _} -> {:halt, {:error, "#{path} isn't what was checked."}}
        {:error, why} -> {:halt, {:error, "#{path}: #{why}"}}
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
