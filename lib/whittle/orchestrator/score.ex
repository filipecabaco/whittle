defmodule Whittle.Orchestrator.Score do
  @moduledoc """
  `whittle orchestrator score`: today's decider, which picks one model, against
  the orchestrator, and against the orchestrator once every specialist each
  part needs is found first (`Whittle.Identify`), on three sets:

    * routing: the requests the decider's gate scores on (`Whittle.Decider.sets/1`:
      the held-out ones, `priv/router/tests.txt` and `none.txt`, and
      `fresh.txt`), each for one model or none. A path is right when what it
      picks, or the first specialist the orchestrator calls, is that one, and
      nothing for none
    * compound: `priv/orchestrator/compound.json`, each needing two or more
      specialists, or one and the large model. A path is right when the same
      specialists answer (`answered/1`: how often each is asked, and in what
      words or order, doesn't matter) and it hands it to the large model just
      when it should: an answer the medium model gives, or Whittle puts
      together (see `Whittle.Orchestrator.compose/2`), isn't handed on.
      Picking one model calls that one, and none hands it on
    * parts: `priv/orchestrator/parts.json`, more of them, as people type:
      typos, long context first, parts only the large model can answer, and
      parts for a maths model. Right as compound is. Its maths rows are also
      said on their own, once there's a maths model

  Each path decides first, as it does in use: what's sure isn't asked of the
  orchestrator. With identifying, a request of several parts is identified
  first (`Whittle.Identify.of/2`), which may leave a decision unsure, and the
  orchestrator is given what was found, to ask those specialists first.

  And, with two or more large models, which one it hands a task to, on
  `priv/orchestrator/large.json`: requests only a large model does, in pairs,
  one a long tool-heavy coding or agent task, the other a quick rewrite or
  short answer. The right model for each is the one installed that did best
  on tool calls, or that reads fastest, by their latest `whittle eval`
  numbers (`Whittle.Large.Choice.pick/2`); without those, it isn't scored, and
  that's said. Each is asked of the orchestrator directly, and it's right
  when it hands it to that model. It's set against always using the default.
  It doesn't change whether the orchestrator is turned on.

  Each reports how many were right, the median and 90th percentile of how
  long it took, and, on the compound sets, the precision and recall of the
  specialists that answered against those wanted, and how many answered that
  weren't wanted (false); on routing, false is how many answered that
  weren't the one wanted. What identifying alone finds is said too, before
  anything's asked: on the compound sets as above, and on routing as if it
  were used on every request.

  With `apply: true`, the orchestrator is turned on only if it's right at
  least as often on routing and more often on the compound sets than the
  decider, and identifying only if it's right at least as often on routing,
  and more often on the compound sets, than the orchestrator alone. The
  scores are kept in `~/.whittle/orchestrator/score.json`.

  It runs the real models, so it isn't run in tests: `:decide`, `:run`,
  `:identify`, `:first`, `:routing`, `:compound` and `:parts` replace them,
  and `:large` (the large models offered, as `Whittle.Large.Choice.offered/1`
  gives them), `:large_cases` and `:run_large` (given a request and those
  offered, gives what `Whittle.Orchestrator.run/2` does), and `:effort`,
  `:labels`, `:engine` and `:default`, as `efforts/4` takes them.
  """
  alias Whittle.{Coordinator, Decide, Decider, Identify, Models, Orchestrator, Runner}
  alias Whittle.Teacher
  alias Whittle.Large.{Choice, Effort, EffortPick}

  @compound ["compound", "parts"]

  @doc """
  Scores the paths. Options: `:apply`, `:say`, and the fakes above: `:identify`
  is given a request and gives what `Whittle.Identify.of/2` does, or is false
  to go without it; `:first` is given a request and what was identified, and
  gives what `Whittle.Orchestrator.run/2` does.
  """
  def run(opts \\ []) do
    say = opts[:say] || fn _ -> :ok end
    decide = opts[:decide] || fn r -> Coordinator.decide(r, entry: :run, sort: &Runner.sort/1, identify: false) end
    orchestrate = opts[:run] || (&Orchestrator.run(&1, entry: :run, identified: false))
    identify = Keyword.get_lazy(opts, :identify, fn -> voting() end)
    first = opts[:first] || (&Orchestrator.run(&1, entry: :run, identified: &2))
    routing = Keyword.get_lazy(opts, :routing, &routing/0)
    compound = Keyword.get_lazy(opts, :compound, &compound/0)
    parts = Keyword.get_lazy(opts, :parts, &parts/0)

    say.("Scoring #{length(routing)} routing requests, #{length(compound)} compound ones and #{length(parts)} of several parts…")

    sets = decided(routing, compound, decide) |> Map.put("parts", Enum.map(parts, &decide(&1, decide)))
    sets = if identify, do: identified(sets, identify, say), else: sets

    say.("Asking the orchestrator what deciding isn't sure of…")
    orchestrated = tried(sets, orchestrate)
    if identify, do: say.("And again, with what identifying found…")
    paths = [{"orchestrator", orchestrated}] ++ if(identify, do: [{"identify", tried_first(sets, first, orchestrated)}], else: [])

    scores = scores(sets, paths)
    found = if identify, do: found(sets), else: %{}

    {choice, efforts} = choice(opts, say)

    better = better?(scores)
    identify_better = identify != false and better?(scores, "identify", "orchestrator")
    if opts[:apply] == true and better, do: Orchestrator.set(true)

    if opts[:apply] == true and identify_better and Orchestrator.on?(),
      do: Identify.set(true, Identify.thresholds())

    record =
      Map.merge(scores, %{
        "date" => Date.to_iso8601(Date.utc_today()),
        "better" => better,
        "identify_better" => identify_better,
        "found" => found,
        "large" => choice,
        "effort" => efforts
      })

    # Laya was only started to vote here, unless identifying is on.
    if not Keyword.has_key?(opts, :identify) and not Identify.on?(), do: stop_voter()
    Models.write_json(file(), record)

    {:ok,
     said(scores, found, better, identify_better, opts[:apply] == true) <>
       "\n\n" <> choice_said(choice) <> "\n\n" <> efforts_said(efforts)}
  end

  @doc "The requests for a large model, as `%{request, needs, pair}`, from `priv/orchestrator/large.json`."
  def large_cases do
    %{"requests" => rows} = [Models.priv(), "orchestrator", "large.json"] |> Path.join() |> File.read!() |> JSON.decode!()
    for %{"request" => request, "needs" => needs} = row <- rows, do: %{request: request, needs: needs, pair: row["pair"]}
  end

  # Each request is asked once, for both: which large model it went to, and how much it said that one thinks first.
  defp choice(opts, say) do
    offered = Keyword.get_lazy(opts, :large, fn -> Choice.offered() end)
    effort = Keyword.get_lazy(opts, :effort, fn -> Effort.offered?(offered) end)
    cases = Keyword.get_lazy(opts, :large_cases, &large_cases/0)
    run = opts[:run_large] || fn r, large -> Orchestrator.run(r, entry: :run, identified: false, large: large, stats: false) end

    outcomes =
      if offered != [] or effort do
        say.("Asking where #{length(cases)} requests for the large model go, and how much it thinks first…")
        Map.new(cases, &{&1.request, run.(&1.request, offered)})
      else
        %{}
      end

    asked = fn r, _ -> outcomes[r] end
    labels = Keyword.get_lazy(opts, :labels, fn -> EffortPick.labels(offered) end)
    engine = opts[:engine] || (&Teacher.engine/1)
    default = Enum.find_value(offered, &(&1[:default] && &1.name)) || Keyword.get_lazy(opts, :default, &Teacher.default/0)
    {choice(cases, offered, asked), efforts(cases, if(effort, do: asked), labels, engine: engine, default: default)}
  end

  @doc """
  How often the orchestrator's effort, on `cases`, each asked of `run` (nil
  when it isn't offered one), matched the one `labels` give for its kind
  (`Whittle.Large.EffortPick.labels/2`): `%{"skipped" => why}`, or
  `%{"matched" => [right, of], "tools" => ..., "quick" => ..., "labels" =>
  %{needs => level}, "from" => %{needs => "evals" | "guess"}}`, and, where
  the evals measured both, the average tokens and ms an answer took at the
  efforts it chose against at the labels', as `"tokens"` and `"ms"`, each
  `[chosen, labels]`. Left out, its effort is the model's default. Options:
  `:engine`, given a name, gives its engine, and `:default`, the default
  model's name.
  """
  def efforts(cases, run, labels, opts \\ [])

  def efforts(_, nil, _, _),
    do: %{"skipped" => "The large model can't be told how much to think first, so the orchestrator isn't asked."}

  def efforts(cases, run, labels, opts) do
    engine = opts[:engine] || (&Teacher.engine/1)
    default = opts[:default]

    rows =
      for c <- cases, label = labels[c.needs], label != nil, o = run.(c.request, []) do
        handed = o.kind == :hand
        model = handed && (o.large || default)
        e = model && engine.(model)
        got = handed && (o.effort || (e && Effort.default(e)))
        want = label["effort"]
        right = handed and (got == want or Effort.same?(e, got, want))
        # Measured for the model it went to, only if that's the one the label is for.
        same = model == label["for"]

        %{
          needs: c.needs,
          right: right,
          chosen: same && EffortPick.at(label, got, e),
          wanted: same && EffortPick.at(label, want, e)
        }
      end

    count = fn rows -> [Enum.count(rows, & &1.right), length(rows)] end
    half = fn needs -> count.(Enum.filter(rows, &(&1.needs == needs))) end
    both = Enum.filter(rows, &(&1.chosen && &1.wanted))

    averaged = fn key ->
      pairs = for r <- both, is_number(r.chosen[key]) and is_number(r.wanted[key]), do: {r.chosen[key], r.wanted[key]}
      if pairs != [], do: [mean(Enum.map(pairs, &elem(&1, 0))), mean(Enum.map(pairs, &elem(&1, 1)))]
    end

    %{
      "matched" => count.(rows),
      "tools" => half.("tools"),
      "quick" => half.("quick"),
      "labels" => Map.new(labels, fn {needs, l} -> {needs, l["effort"]} end),
      "from" => Map.new(labels, fn {needs, l} -> {needs, l["from"]} end),
      "tokens" => averaged.("tokens"),
      "ms" => averaged.("ms")
    }
    |> Map.reject(fn {_, v} -> is_nil(v) end)
  end

  defp mean(values), do: round(Enum.sum(values) / length(values))

  @doc "What `efforts/4` found, for people."
  def efforts_said(%{"skipped" => why}), do: "How much the large model thinks first: " <> why

  def efforts_said(e) do
    of = fn [right, n] -> "#{right} of #{n}" end

    labels =
      Enum.map_join(["tools", "quick"], ", ", fn needs ->
        from = if e["from"][needs] == "evals", do: "by the evals", else: "a fixed guess"
        "#{e["labels"][needs]} for #{needs} (#{from})"
      end)

    measured =
      [
        e["tokens"] &&
          "~#{Enum.at(e["tokens"], 0)} tokens an answer at the efforts it chose, ~#{Enum.at(e["tokens"], 1)} at the labels'",
        e["ms"] && "~#{Enum.at(e["ms"], 0)} ms against ~#{Enum.at(e["ms"], 1)} ms"
      ]
      |> Enum.reject(&is_nil/1)

    "How much the large model thinks first (#{labels}):\n" <>
      "  orchestrator #{of.(e["matched"])} as labelled (tools #{of.(e["tools"])}, quick #{of.(e["quick"])})" <>
      if(measured != [], do: "\n  the evals measured " <> Enum.join(measured, ", "), else: "")
  end

  @doc """
  How the orchestrator chose between the large models `offered` on `cases`,
  each asked of `run`, against always the default: `%{"skipped" => why}` when
  there's nothing to choose between, or no eval numbers to tell which is
  right, else `%{"orchestrator" => [right, of], "default" => [right, of],
  "tools" => ..., "quick" => ..., "wanted" => %{needs => name}}`, `tools` and
  `quick` the orchestrator's on each half.
  """
  def choice(cases, offered, run) do
    wanted = Map.new(["tools", "quick"], &{&1, Choice.pick(&1, offered)})
    default = Enum.find_value(offered, &(&1[:default] && &1.name))
    cases = Enum.filter(cases, &wanted[&1.needs])

    cond do
      offered == [] ->
        %{"skipped" => "There's one large model or none here, so there's no choice to score."}

      cases == [] ->
        %{
          "skipped" =>
            "No two large models have the eval numbers to tell which is right, so choosing one wasn't scored. Try: whittle eval NAME"
        }

      true ->
        rows =
          for c <- cases do
            o = run.(c.request, offered)
            %{needs: c.needs, want: wanted[c.needs], got: (o.kind == :hand && (o.large || default)) || nil}
          end

        count = fn rows, got -> [Enum.count(rows, &(got.(&1) == &1.want)), length(rows)] end
        half = fn needs -> Enum.filter(rows, &(&1.needs == needs)) end

        %{
          "orchestrator" => count.(rows, & &1.got),
          "default" => count.(rows, fn _ -> default end),
          "tools" => count.(half.("tools"), & &1.got),
          "quick" => count.(half.("quick"), & &1.got),
          "wanted" => Map.reject(wanted, fn {_, v} -> is_nil(v) end),
          "default_model" => default
        }
    end
  end

  @doc "What `choice/3` found, for people."
  def choice_said(%{"skipped" => why}), do: "Choosing the large model: " <> why

  def choice_said(c) do
    wanted = Enum.map_join(c["wanted"], ", ", fn {needs, name} -> "#{name} for #{needs}" end)
    of = fn [right, n] -> "#{right} of #{n}" end

    "Choosing the large model (#{wanted}, by their eval numbers):\n" <>
      "  orchestrator #{of.(c["orchestrator"])} right (tools #{of.(c["tools"])}, quick #{of.(c["quick"])})\n" <>
      "  always the default#{if c["default_model"], do: " (#{c["default_model"]})"} #{of.(c["default"])} right"
  end

  # Identifying as in use, with the Laya that votes, which has a port of its own for it.
  defp voting do
    if Decider.set_up?(), do: Decider.port!()
    fn r -> Identify.of(r, sort: &Runner.sort/1) end
  end

  defp stop_voter, do: if(v = Decider.voter(), do: Whittle.Engine.Served.stop(v))

  @doc "Where the last scores are kept."
  def file, do: Path.join([Models.home(), "orchestrator", "score.json"])

  @doc "The routing requests, as `{text, model}` with nil for none."
  def routing, do: for({_, rows} <- Decider.sets(Decider.Data.items(Decide.offered())), row <- rows, do: row)

  @doc "The compound requests for models that are added, as `%{request, calls, large, tags}`."
  def compound, do: rows("compound.json")

  @doc """
  The requests of several parts (`priv/orchestrator/parts.json`) for models
  that are added, as `%{request, calls, large, tags}`. With `all: true`,
  every one, as for a maths model that isn't added yet.
  """
  def parts(opts \\ []), do: rows("parts.json", opts)

  defp rows(file, opts \\ []) do
    installed = MapSet.new(Models.all(), & &1["name"])
    %{"requests" => rows} = [Models.priv(), "orchestrator", file] |> Path.join() |> File.read!() |> JSON.decode!()

    for %{"request" => request, "calls" => calls, "large" => large} = row <- rows,
        opts[:all] == true or Enum.all?(calls, &(&1 in installed)),
        do: %{request: request, calls: calls, large: large, tags: row["tags"] || []}
  end

  @doc """
  The rows of both sets, `%{"routing" => rows, "compound" => rows}`, each decided
  once by `decide`, as in use: a row's `decider` is what picking one model does.
  """
  def decided(routing, compound, decide) do
    rows = fn list -> Enum.map(list, &decide(&1, decide)) end
    %{"routing" => rows.(Enum.map(routing, fn {text, want} -> %{request: text, want: want} end)), "compound" => rows.(compound)}
  end

  defp decide(row, decide) do
    {ms, d} = timed(fn -> decide.(row.request) end)
    Map.merge(row, %{decision: d, decider: %{calls: List.wrap(d.model), large: d.model == nil, pick: d.model, ms: ms}})
  end

  @doc """
  Each row of `sets` identified once by `identify`: what was found (`found`),
  how long it took (`found_ms`), whether it has several parts, and the
  decision as identifying leaves it (`settled`), which it only changes for a
  request of several parts, as in use.
  """
  def identified(sets, identify, say \\ fn _ -> :ok end) do
    say.("Identifying the specialists each part needs…")

    Map.new(sets, fn {set, rows} ->
      {set,
       Enum.map(rows, fn row ->
         {ms, id} = timed(fn -> identify.(row.request) end)
         several = match?(%Identify{parts: [_, _ | _]}, id)
         settled = if several, do: Identify.settle(row.decision, id), else: row.decision
         Map.merge(row, %{found: id, found_ms: ms, settled: settled, several: several})
       end)}
    end)
  end

  @doc """
  What a path does with each row of `sets`, by set: what's sure is as deciding
  left it, and only the rest is asked of `orchestrate`, as in use.
  """
  def tried(sets, orchestrate), do: Map.new(sets, fn {set, rows} -> {set, Enum.map(rows, &tried_one(&1, orchestrate))} end)

  defp tried_one(row, orchestrate) do
    if Orchestrator.sure?(row.decision) do
      row.decider
    else
      {ms, o} = timed(fn -> orchestrate.(row.request) end)
      outcome(o, row.decider.ms + ms)
    end
  end

  @doc """
  As `tried/2`, with the decision identifying leaves, and the orchestrator
  given what was found, by `first`. Identifying only takes time for a request
  of several parts, and changes nothing for one of one, so that's as
  `orchestrated`, by set, has it.
  """
  def tried_first(sets, first, orchestrated) do
    Map.new(sets, fn {set, rows} ->
      {set,
       Enum.zip(rows, orchestrated[set])
       |> Enum.map(fn {row, before} ->
         extra = if row.several, do: row.found_ms, else: 0

         cond do
           not row.several ->
             before

           Orchestrator.sure?(row.settled) ->
             %{row.decider | ms: row.decider.ms + extra}

           true ->
             {ms, o} = timed(fn -> first.(row.request, row.found) end)
             outcome(o, row.decider.ms + extra + ms)
         end
       end)}
    end)
  end

  defp outcome(o, ms) do
    calls = answered(o.steps)
    %{calls: calls, large: o.kind == :hand, pick: List.first(calls), ms: ms}
  end

  @doc """
  The specialists that answered, from an outcome's `steps`: those that said
  something, or would have changed something. One that failed wasn't asked
  anything it took, so it doesn't count as called; asked again in other
  words, it counts once it answers.
  """
  def answered(steps) do
    for %{model: m, tool: t, outcome: o} <- steps,
        is_binary(m),
        t not in [nil, "hand_to_large", "memory_search"],
        o in [:passed, :unverified, :proposed],
        do: m
  end

  @doc """
  How each path did on each set: today's decider, and each of `paths`, as
  `[{name, tried}]`, `tried` as `tried/2` gives it.
  """
  def scores(sets, paths) do
    for {set, rows} <- sets, into: %{} do
      right? = if set == "routing", do: &routed?/2, else: &compound?/2
      paths = [{"decider", Enum.map(rows, & &1.decider)} | Enum.map(paths, fn {name, tried} -> {name, tried[set]} end)]
      {set, Map.new(paths, fn {name, got} -> {name, scored(set, rows, got, right?)} end)}
    end
  end

  defp routed?(row, got), do: got.pick == row.want
  defp compound?(row, got), do: MapSet.new(got.calls) == MapSet.new(row.calls) and got.large == row.large

  defp scored(set, rows, got, right?) do
    ms = got |> Enum.map(& &1.ms) |> Enum.sort()
    pairs = Enum.zip(rows, got)

    base = %{
      "right" => Enum.count(pairs, fn {row, g} -> right?.(row, g) end),
      "of" => length(rows),
      "median_ms" => at(ms, 0.5),
      "p90_ms" => at(ms, 0.9)
    }

    if set == "routing" do
      Map.put(base, "false", Enum.sum_by(pairs, fn {row, g} -> length(Enum.uniq(g.calls) -- List.wrap(row.want)) end))
    else
      counts = for {row, g} <- pairs, do: Identify.compare(g.calls, row.calls)
      maths = for {row, g} <- pairs, "maths" in (row[:tags] || []), do: right?.(row, g)
      others = for {row, g} <- pairs, "maths" not in (row[:tags] || []), do: right?.(row, g)

      base
      |> Map.merge(Map.take(Identify.totals(counts), ["precision", "recall", "false"]))
      |> Map.put("large_right", Enum.count(pairs, fn {row, g} -> g.large == row.large end))
      |> Map.put("without_maths", [Enum.count(others, & &1), length(others)])
      |> Map.merge(if maths == [], do: %{}, else: %{"maths" => [Enum.count(maths, & &1), length(maths)]})
    end
  end

  @doc """
  What identifying alone found, by set, against what each row wants: on the
  compound sets, `Whittle.Identify.totals/1` of the strong specialists found;
  on routing, the same against the one wanted, or none, as if it were used on
  every request. With how many had several parts, and the median and 90th
  percentile of how long it took.
  """
  def found(sets) do
    for {set, [%{found: _} | _] = rows} <- sets, into: %{} do
      want = fn row -> if set == "routing", do: List.wrap(row.want), else: row.calls end
      counts = for row <- rows, do: Identify.compare(row.found.models, want.(row))
      ms = rows |> Enum.map(& &1.found_ms) |> Enum.sort()

      {set,
       Map.merge(Identify.totals(counts), %{
         "median_ms" => at(ms, 0.5),
         "p90_ms" => at(ms, 0.9),
         "several" => Enum.count(rows, & &1.several)
       })}
    end
  end

  defp at([], _), do: 0
  defp at(sorted, q), do: Enum.at(sorted, min(length(sorted) - 1, ceil(q * length(sorted)) - 1))

  @doc """
  Whether `path` is right at least as often as `against` on routing, and more
  often on the compound sets (compound and parts together, those there are).
  """
  def better?(scores, path \\ "orchestrator", against \\ "decider") do
    r = scores["routing"]
    compound = fn p -> Enum.sum(for set <- @compound, s = scores[set], s[p], do: s[p]["right"]) end

    r[path] != nil and r[path]["right"] >= r[against]["right"] and compound.(path) > compound.(against)
  end

  @doc "A line for each set and path, for people."
  def lines(scores, paths) do
    for set <- ["routing" | @compound], path <- paths, s = scores[set] && scores[set][path] do
      more =
        case s do
          %{"precision" => p, "recall" => r, "false" => f} -> ", precision #{p}, recall #{r}, #{f} false"
          %{"false" => f} -> ", #{f} false"
          _ -> ""
        end

      maths = if s["maths"], do: " (maths #{Enum.join(s["maths"], " of ")})", else: ""

      "  #{String.pad_trailing(set, 9)} #{String.pad_trailing(path, 13)} #{s["right"]} of #{s["of"]} right#{maths}, median #{s["median_ms"]} ms, p90 #{s["p90_ms"]} ms#{more}"
    end
  end

  defp said(scores, found, better, identify_better, apply?) do
    identifying? = Map.has_key?(scores["routing"], "identify")
    lines = lines(scores, ["decider", "orchestrator"] ++ if(identifying?, do: ["identify"], else: []))

    found_lines =
      for set <- ["routing" | @compound], f = found[set] do
        "  #{String.pad_trailing(set, 9)} precision #{f["precision"]}, recall #{f["recall"]}, #{f["false"]} false, #{f["exact"]} of #{f["of"]} just right, median #{f["median_ms"]} ms"
      end

    found_lines = if found_lines == [], do: [], else: ["", "What identifying alone finds, before anything's asked:" | found_lines]

    verdict =
      cond do
        better and apply? -> "The orchestrator did better, so it's on now. whittle orchestrator off stops it."
        better -> "The orchestrator did better. To use it: whittle orchestrator on (or score again with --apply)."
        apply? -> "The orchestrator didn't do better on both, so nothing changed."
        true -> "The orchestrator didn't do better on both."
      end

    identified =
      cond do
        not identifying? ->
          []

        identify_better and apply? and Identify.on?() ->
          [
            "Identifying first did better than the orchestrator alone, so it's on now. whittle orchestrator identify off stops it."
          ]

        identify_better ->
          ["Identifying first did better than the orchestrator alone. To use it: whittle orchestrator identify on."]

        true ->
          ["Identifying first didn't do better than the orchestrator alone on both, so it stays as it was."]
      end

    Enum.join(lines ++ found_lines ++ ["", verdict] ++ identified, "\n")
  end

  defp timed(fun) do
    {us, got} = :timer.tc(fun)
    {div(us, 1000), got}
  end
end
