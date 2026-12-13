defmodule Whittle.Orchestrator.Score do
  @moduledoc """
  `whittle orchestrator score`: today's decider, which picks one model, against
  the orchestrator, on two sets:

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

  Both paths decide first, as they do in use: what's sure isn't asked of the
  orchestrator. Each reports how many were right, and the median and 90th
  percentile of how long it took. With `apply: true`, the orchestrator is
  turned on only if it's right at least as often on routing and more often on
  compound. The scores are kept in `~/.whittle/orchestrator/score.json`.

  It runs the real models, so it isn't run in tests: `:decide`, `:run`,
  `:routing` and `:compound` replace them.
  """
  alias Whittle.{Coordinator, Decide, Decider, Models, Orchestrator, Runner}

  @doc "Scores both paths. Options: `:apply`, `:say`, and the fakes above."
  def run(opts \\ []) do
    say = opts[:say] || fn _ -> :ok end
    decide = opts[:decide] || fn r -> Coordinator.decide(r, entry: :run, sort: &Runner.sort/1) end
    orchestrate = opts[:run] || (&Orchestrator.run(&1, entry: :run))
    routing = Keyword.get_lazy(opts, :routing, &routing/0)
    compound = Keyword.get_lazy(opts, :compound, &compound/0)

    say.("Scoring #{length(routing)} routing requests and #{length(compound)} compound ones, each both ways…")
    sets = decided(routing, compound, decide)
    scores = scores(sets, [{"orchestrator", tried(sets, orchestrate)}])

    better = better?(scores)
    applied = opts[:apply] == true and better
    if applied, do: Orchestrator.set(true)

    Models.write_json(file(), Map.merge(scores, %{"date" => Date.to_iso8601(Date.utc_today()), "better" => better}))
    {:ok, said(scores, better, opts[:apply] == true)}
  end

  @doc "Where the last scores are kept."
  def file, do: Path.join([Models.home(), "orchestrator", "score.json"])

  @doc "The routing requests, as `{text, model}` with nil for none."
  def routing, do: for({_, rows} <- Decider.sets(Decider.Data.items(Decide.offered())), row <- rows, do: row)

  @doc "The compound requests for models that are added, as `%{request, calls, large}`."
  def compound do
    installed = MapSet.new(Models.all(), & &1["name"])
    %{"requests" => rows} = [Models.priv(), "orchestrator", "compound.json"] |> Path.join() |> File.read!() |> JSON.decode!()

    for %{"request" => request, "calls" => calls, "large" => large} <- rows,
        Enum.all?(calls, &(&1 in installed)),
        do: %{request: request, calls: calls, large: large}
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
  What a path does with each row of `sets`, by set: what's sure is as deciding
  left it, and only the rest is asked of `orchestrate`, as in use.
  """
  def tried(sets, orchestrate), do: Map.new(sets, fn {set, rows} -> {set, Enum.map(rows, &tried_one(&1, orchestrate))} end)

  defp tried_one(row, orchestrate) do
    if Orchestrator.sure?(row.decision) do
      row.decider
    else
      {ms, o} = timed(fn -> orchestrate.(row.request) end)
      calls = answered(o.steps)
      %{calls: calls, large: o.kind == :hand, pick: List.first(calls), ms: row.decider.ms + ms}
    end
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
      {set, Map.new(paths, fn {name, got} -> {name, scored(rows, got, right?)} end)}
    end
  end

  defp routed?(row, got), do: got.pick == row.want
  defp compound?(row, got), do: MapSet.new(got.calls) == MapSet.new(row.calls) and got.large == row.large

  defp scored(rows, got, right?) do
    ms = got |> Enum.map(& &1.ms) |> Enum.sort()

    %{
      "right" => Enum.zip(rows, got) |> Enum.count(fn {row, g} -> right?.(row, g) end),
      "of" => length(rows),
      "median_ms" => at(ms, 0.5),
      "p90_ms" => at(ms, 0.9)
    }
  end

  defp at([], _), do: 0
  defp at(sorted, q), do: Enum.at(sorted, min(length(sorted) - 1, ceil(q * length(sorted)) - 1))

  @doc "Whether `path` is right at least as often as today's decider on routing, and more often on compound."
  def better?(%{"routing" => r, "compound" => c}, path \\ "orchestrator"),
    do: r[path]["right"] >= r["decider"]["right"] and c[path]["right"] > c["decider"]["right"]

  @doc "A line for each set and path, for people."
  def lines(scores, paths) do
    for set <- ["routing", "compound"], path <- paths, s = scores[set][path] do
      "  #{String.pad_trailing(set, 9)} #{String.pad_trailing(path, 13)} #{s["right"]} of #{s["of"]} right, median #{s["median_ms"]} ms, p90 #{s["p90_ms"]} ms"
    end
  end

  defp said(scores, better, apply?) do
    lines = lines(scores, ["decider", "orchestrator"])

    verdict =
      cond do
        better and apply? -> "The orchestrator did better, so it's on now. whittle orchestrator off stops it."
        better -> "The orchestrator did better. To use it: whittle orchestrator on (or score again with --apply)."
        apply? -> "The orchestrator didn't do better on both, so nothing changed."
        true -> "The orchestrator didn't do better on both."
      end

    Enum.join(lines ++ ["", verdict], "\n")
  end

  defp timed(fun) do
    {us, got} = :timer.tc(fun)
    {div(us, 1000), got}
  end
end
