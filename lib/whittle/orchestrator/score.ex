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
      specialists, or one and the large model. A path is right when it calls
      the same specialists and hands it to the large model just when it should.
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
    picked = fn rows -> Enum.map(rows, &both(&1, decide, orchestrate)) end
    r = picked.(Enum.map(routing, fn {text, want} -> %{request: text, want: want} end))
    c = picked.(compound)

    scores = %{
      "routing" => %{"decider" => scored(r, :decider, &routed?/2), "orchestrator" => scored(r, :orchestrator, &routed?/2)},
      "compound" => %{"decider" => scored(c, :decider, &compound?/2), "orchestrator" => scored(c, :orchestrator, &compound?/2)}
    }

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

  # Decided once, as both paths are. Only what isn't sure goes on to the orchestrator.
  defp both(row, decide, orchestrate) do
    {d_ms, d} = timed(fn -> decide.(row.request) end)
    one = %{calls: List.wrap(d.model), large: d.model == nil, pick: d.model, ms: d_ms}

    other =
      if Orchestrator.sure?(d) do
        one
      else
        {o_ms, o} = timed(fn -> orchestrate.(row.request) end)
        calls = for %{model: m, tool: t} <- o.steps, is_binary(m), t not in [nil, "hand_to_large", "memory_search"], do: m
        %{calls: calls, large: o.kind == :hand, pick: List.first(calls), ms: d_ms + o_ms}
      end

    Map.merge(row, %{decider: one, orchestrator: other})
  end

  defp routed?(row, got), do: got.pick == row.want
  defp compound?(row, got), do: MapSet.new(got.calls) == MapSet.new(row.calls) and got.large == row.large

  defp scored(rows, path, right?) do
    ms = rows |> Enum.map(&get_in(&1, [path, :ms])) |> Enum.sort()

    %{
      "right" => Enum.count(rows, &right?.(&1, &1[path])),
      "of" => length(rows),
      "median_ms" => at(ms, 0.5),
      "p90_ms" => at(ms, 0.9)
    }
  end

  defp at([], _), do: 0
  defp at(sorted, q), do: Enum.at(sorted, min(length(sorted) - 1, ceil(q * length(sorted)) - 1))

  @doc "Whether the orchestrator is right at least as often on routing, and more often on compound."
  def better?(%{"routing" => r, "compound" => c}),
    do: r["orchestrator"]["right"] >= r["decider"]["right"] and c["orchestrator"]["right"] > c["decider"]["right"]

  defp said(scores, better, apply?) do
    lines =
      for set <- ["routing", "compound"], path <- ["decider", "orchestrator"] do
        s = scores[set][path]

        "  #{String.pad_trailing(set, 9)} #{String.pad_trailing(path, 13)} #{s["right"]} of #{s["of"]} right, median #{s["median_ms"]} ms, p90 #{s["p90_ms"]} ms"
      end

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
