defmodule Whittle.Eval.Added do
  @moduledoc """
  Eval suites someone else wrote: a person's own file, one shared in the
  index, or one an agent wrote. `whittle eval add`, `remove`, `search`, and
  `whittle eval make --brief` and `--draft`, and `whittle mcp`'s `eval_brief`
  and `eval_check`.

  Whittle's checks decide, as they do for a suite a large model writes
  (`Whittle.Eval.Make`): the ones that need no model (`checks/2`) whenever
  one's added or checked, and the ones that do (`Whittle.Eval.Make.tried_by_models/2`)
  for a draft, when there's a large model. Adding is the person's: it's shown
  to them and they're asked, as `whittle add` asks.

  Each one added or checked as a draft adds a line to `made.jsonl`, in the
  format `Whittle.Eval.Make.record/3` keeps, with `by` saying who wrote it:
  `"file"`, `"index"` or `"agent"`, and whether it was kept.
  """
  alias Whittle.{Cleaner, Index, Models, Teacher}
  alias Whittle.Eval.{Make, Suite}

  @biggest 500_000

  ## The brief

  @doc "What an agent's told about writing a suite: `priv/evals/BRIEF.md`, with the format and an example from Whittle's own."
  def brief do
    [example | _] = Make.examples()

    Path.join([Models.priv(), "evals", "BRIEF.md"])
    |> File.read!()
    |> String.replace("<!-- format -->", String.trim(Make.format()))
    |> String.replace("<!-- example -->", String.trim(Make.encoded(example)))
  end

  ## The checks

  @doc """
  The checks that need no model, on a suite's JSON text: `%{suite, name,
  problems}`. `suite` is nil if it isn't a JSON object, and has no `"name"`.
  `name` is the one it'll be added as: what it says it's called, or else
  `named`, such as its file's name. With `exact`, it must be `named`, as a
  shared one must be called what it's listed as. Each problem is `%{case,
  check, why}` (see `Whittle.Eval.Make.found/2`), and `name` and `secrets`
  are checks here too.
  """
  def checks(text, named \\ nil, exact \\ false) do
    suite =
      case byte_size(text) <= @biggest && JSON.decode(text) do
        {:ok, %{} = s} -> s
        _ -> nil
      end

    said = if is_map(suite) and is_binary(suite["name"]), do: suite["name"]
    name = said || named
    n = if suite && is_list(suite["cases"]), do: max(length(suite["cases"]), 1), else: 1

    naming =
      cond do
        not Suite.name?(name) ->
          [~s(It needs a name, lowercase letters, digits and dashes, as its file's name or its "name".)]

        name in Suite.builtin() ->
          ["#{name} is one of Whittle's own suites. Choose another name."]

        exact and name != named ->
          ["It says it's called #{String.slice(name, 0, 48)}, not #{named}."]

        true ->
          []
      end

    {_, keys} = Cleaner.secrets(text)
    secrets = if keys > 0, do: ["It has what looks like a key or token. No secrets in a suite: take it out."], else: []

    problems =
      Make.found(suite, n) ++
        Enum.map(naming, &%{case: nil, check: "name", why: &1}) ++ Enum.map(secrets, &%{case: nil, check: "secrets", why: &1})

    %{suite: suite && Map.delete(suite, "name"), name: name, problems: problems}
  end

  @doc """
  A suite someone else wrote, checked as `whittle eval make --draft` and
  `eval_check` check it: those that need no model, and, with `models` true and
  only if those pass, those that do, against `reference` or the default large
  model. A stable map: `ok`, `name`, `cases`, `problems` (each `%{case, check,
  why}`), `dropped` (the ids of cases the reference failed), `trivial` (those
  the smallest other large model passed too), `skipped` (checks not run, and
  `why`), `reference` and `small`. Logged in `made.jsonl`, by `"agent"`.
  """
  def draft_checks(text, opts \\ []) do
    c = checks(text, opts[:name])
    cases = if c.suite && is_list(c.suite["cases"]), do: length(c.suite["cases"]), else: 0

    {models, skipped} =
      cond do
        opts[:models] != true ->
          {nil, %{checks: ~w(solvable trivial), why: "They need a large model. Ask for them with with_models."}}

        c.problems != [] ->
          {nil, %{checks: ~w(solvable trivial), why: "The other checks must pass first."}}

        opts[:reference] == nil and Teacher.default() == nil ->
          {nil, %{checks: ~w(solvable trivial), why: "There's no large model here. Add one: whittle large add"}}

        true ->
          case Make.tried_by_models(Map.put(c.suite, "name", c.name), reference: opts[:reference], say: opts[:say]) do
            {:ok, m} -> {m, nil}
            {:error, why} -> {nil, %{checks: ~w(solvable trivial), why: why}}
          end
      end

    {solvable, trivial} =
      case models do
        nil ->
          {[], []}

        m ->
          {for(d <- m.dropped, do: %{case: d.id, check: "solvable", why: "#{m.reference} couldn't do it: #{d.why}"}),
           for(t <- m.smalls || [], t.result.pass, do: t.id)}
      end

    dropped = Enum.map(solvable, & &1.case)
    all_dropped = models != nil and cases > 0 and length(dropped) == cases
    problems = c.problems ++ solvable

    result = %{
      ok: problems == [],
      name: c.name,
      cases: cases,
      problems: problems,
      dropped: dropped,
      trivial: trivial,
      all_dropped: all_dropped,
      skipped: skipped,
      reference: models && models.reference,
      small: models && models.small,
      note: models && models.note
    }

    if c.suite, do: log(text, c, "agent", false, false, models)
    result
  end

  @doc "`whittle eval make --draft FILE`: checked, never added. `{:ok, said}` or `{:error, said}`."
  def draft(file, opts \\ []) do
    json? = opts[:json] == true
    say = if json?, do: fn _ -> :ok end, else: &IO.puts/1

    case read(file) do
      {:ok, text} ->
        r = draft_checks(text, name: Path.basename(file, ".json"), models: true, reference: opts[:reference], say: say)

        cond do
          json? -> {:ok, JSON.encode!(r)}
          r.ok -> {:ok, said(r) <> "\n\nTo add it: whittle eval add #{file}"}
          true -> {:error, said(r)}
        end

      {:error, why} ->
        if json?,
          do: {:ok, JSON.encode!(%{ok: false, cases: 0, problems: [%{case: nil, check: "file", why: why}]})},
          else: {:error, why}
    end
  end

  @doc "What `draft_checks/2` found, for a person or an agent to read."
  def said(r) do
    head =
      cond do
        r.ok -> "#{r.name}: #{r.cases} cases. It passes Whittle's checks."
        true -> "#{r.name || "It"}: #{r.cases} cases. Put these right, then check it again:"
      end

    problems = for p <- r.problems, do: "- #{if p.case, do: "#{p.case}, ", else: ""}#{p.check}: #{p.why}"

    extra =
      [
        r.all_dropped && "#{r.reference} couldn't do any of the cases, so it would be refused.",
        r.trivial != [] && "#{r.small} passed #{Enum.join(r.trivial, ", ")} too, so those tell you little.",
        r.note,
        r.skipped && "Not run: #{Enum.join(r.skipped.checks, " and ")}. #{r.skipped.why}"
      ]
      |> Enum.filter(&is_binary/1)

    Enum.join([Enum.join([head | problems], "\n") | extra], "\n\n")
  end

  ## Adding and removing

  @doc """
  `whittle eval add FILE|NAME [--yes]`: a file, or a suite shared in the index,
  checked, shown and, once the person says yes, kept in `~/.whittle/evals`.
  `ask` is given the question and says yes or no. `{:ok, said}` or `{:error, why}`.
  """
  def add(source, opts \\ [], ask \\ &agree?/1) do
    with {:ok, text, by, name} <- source(source) do
      c = checks(text, name, by == "index")

      cond do
        c.problems != [] ->
          if c.suite, do: log(text, c, by, false, false, nil)

          {:error,
           "#{c.name || source} doesn't pass Whittle's checks, so it wasn't added:\n" <>
             Enum.map_join(c.problems, "\n", &"- #{if &1.case, do: "#{&1.case}, ", else: ""}#{&1.why}")}

        true ->
          file = Path.join(Suite.user_dir(), "#{c.name}.json")
          there = if File.exists?(file), do: " It replaces the one there.", else: ""
          IO.puts(shown(c, by))

          kept =
            cond do
              opts[:yes] -> {:kept, false}
              ask.("Add it to #{file}?#{there} [y/N] ") -> {:kept, true}
              true -> :declined
            end

          case kept do
            {:kept, person?} ->
              added = %{"by" => by, "at" => System.os_time(:second), "sha256" => Index.sha256(text)}
              Models.write(file, Make.encoded(Map.put(c.suite, "added", added)))
              log(text, c, by, true, person?, nil)
              {:ok, "Added. Run it with: whittle eval LARGE --suite #{c.name}"}

            :declined ->
              log(text, c, by, false, false, nil)
              {:ok, "Not added."}
          end
      end
    end
  end

  # A file, if it looks like one; a shared suite's name otherwise.
  defp source(source) do
    cond do
      String.contains?(source, "/") or String.ends_with?(source, ".json") or File.regular?(source) ->
        with {:ok, text} <- read(source), do: {:ok, text, "file", Path.basename(source, ".json")}

      Suite.name?(source) ->
        with {:ok, text, e} <- Index.fetch_eval(source), do: {:ok, text, "index", e["name"]}

      true ->
        {:error, "Give a suite's file, or the name of a shared one: whittle eval search"}
    end
  end

  defp read(file) do
    case File.stat(file) do
      {:ok, %{type: :regular, size: size}} when size <= @biggest -> File.read(file)
      {:ok, %{type: :regular}} -> {:error, "#{file} is too big to be a suite."}
      _ -> {:error, "There's no file called #{file}."}
    end
  end

  # What the person reads before they say yes.
  defp shown(c, by) do
    suite = c.suite
    rules = suite["cases"] |> Enum.flat_map(&Map.keys(&1["expect"])) |> Enum.uniq()
    tools = Map.keys(suite["tools"] || %{})
    from = %{"file" => "from a file", "index" => "shared in the index"}[by]

    [
      "#{c.name}: #{suite["about"]}",
      "#{length(suite["cases"])} cases, #{from}. They check: #{Enum.join(rules, ", ")}." <>
        if(tools == [], do: "", else: " Tools offered: #{Enum.join(tools, ", ")}."),
      "It passes the checks that need no model: it loads, its tools and calls agree, no answer is in its question, and it has no keys. " <>
        "Whether a large model can do each case, and whether every model passes it, weren't checked, as they need one. To check those: whittle eval make --draft FILE"
    ]
    |> Enum.join("\n\n")
  end

  @doc "`whittle eval remove NAME [--yes]`: one of yours, once the person says yes."
  def remove(name, opts \\ [], ask \\ &agree?/1) do
    cond do
      name in Suite.builtin() and name not in Suite.yours() ->
        {:error, "#{name} is one of Whittle's own suites, and stays."}

      name not in Suite.yours() ->
        {:error, "You have no suite called #{String.slice(name, 0, 48)}. See: whittle eval suites"}

      opts[:yes] || ask.("Remove #{name}, in #{Suite.user_dir()}? [y/N] ") ->
        File.rm!(Path.join(Suite.user_dir(), "#{name}.json"))
        {:ok, "Removed #{name}."}

      true ->
        {:ok, "Not removed."}
    end
  end

  defp agree?(question) do
    answer = IO.gets(question)
    is_binary(answer) and answer =~ ~r/\Ay/i
  end

  ## The index

  @doc "`whittle eval search [WORDS]`: the suites shared in the index whose name or about has every word."
  def search(words) do
    with {:ok, list} <- Index.evals() do
      case Index.search(list, Enum.join(words, " ")) do
        [] ->
          {:ok, "None found."}

        found ->
          {:ok,
           Enum.map_join(found, "\n", fn e ->
             "#{String.pad_trailing(e["name"], 22)}#{e["about"]}  (#{e["cases"]} cases, by #{e["author"]})"
           end) <> "\n\nTo add one: whittle eval add NAME"}
      end
    end
  end

  ## Where one came from

  @doc """
  Where a suite came from: `"whittle"` for Whittle's own, `"made"` for one a
  large model wrote here, `"file"` or `"index"` for one added, and `"yours"`
  for one put in `~/.whittle/evals` by hand.
  """
  def origin(%{"from" => "whittle"}), do: "whittle"
  def origin(%{"added" => %{"by" => by}}) when by in ~w(file index), do: by
  def origin(%{"made" => %{}}), do: "made"
  def origin(_), do: "yours"

  ## made.jsonl

  # As `Whittle.Eval.Make.record/3` keeps a suite a large model wrote.
  defp log(text, c, by, kept, person?, models) do
    results = fn tried -> tried && Make.results(tried) end

    Make.log(%{
      "at" => System.os_time(:second),
      "whittle" => to_string(Application.spec(:whittle, :vsn)),
      "name" => c.name,
      "yours" => kept,
      "subject" => %{"kind" => by, "name" => c.name, "hash" => Index.sha256(text)},
      "writer" => by,
      "by" => by,
      "prompt" => nil,
      "written" => c.suite,
      "suite" => c.suite,
      "checks" => %{
        "tries" => [%{"try" => 1, "problems" => Enum.map(c.problems, & &1.why)}],
        "dropped" => for(d <- (models && models.dropped) || [], do: %{"id" => d.id, "why" => d.why}),
        "small" => models && models.small,
        "note" => models && models.note
      },
      "reference" => models && %{"name" => models.reference, "results" => results.(models.tried)},
      "small" => models && models.small && %{"name" => models.small, "results" => results.(models.smalls)},
      "kept" => kept,
      "kept_by_person" => person?
    })
  end
end
