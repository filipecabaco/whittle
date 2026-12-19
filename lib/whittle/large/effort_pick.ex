defmodule Whittle.Large.EffortPick do
  @moduledoc """
  How much a large model should think first for each kind of request the
  orchestrator is taught with, from what `whittle eval` measured on this Mac:
  the cheapest effort that didn't lose accuracy. The same every time from the
  same runs, never asked of a model.

  A kind is read from the suites that stand for it:

    * `"tools"`, a long tool-heavy coding or agent task: tool calls, refs and
      JSON, all three
    * `"quick"`, a quick rewrite or short answer: JSON and refs, short
      answers read right and said in the shape asked, without the tool calls

  For a model, its finished runs are grouped by the effort they were taken at
  (`opts`' `effort`), levels it's sent the same way as one
  (`Whittle.Large.Effort.same?/3`), named by the level it's sent as. A run
  that didn't keep its effort doesn't count. Each suite comes from the newest
  run at that effort that has it, without a skill. An effort counts for a
  kind only when it has every one of the kind's suites.

  Each effort that counts has a pass rate: the attempts passed over the
  attempts made, across the kind's suites. The best is the highest. The
  effort picked is the lowest whose rate is within one failed attempt per
  suite of the best's, `suites / attempts` at that effort: so 107 of 108 and
  105 of 108 over three suites are as good as each other, and 90 of 108 is
  worse than 107. On a tie, the lower.

  With fewer than two efforts measured, nothing says one beats another, so
  it's the fixed guess (`guess/0`): high for tool work, none for a quick one.
  """
  alias Whittle.Teacher
  alias Whittle.Large.{Choice, Effort}
  alias Whittle.Eval.Store

  @kinds [{"tools", ["tools", "refs", "json"]}, {"quick", ["json", "refs"]}]
  @guess %{"tools" => "high", "quick" => "none"}
  @runs 200

  @doc "The kinds of request, each with the suites it's read from."
  def kinds, do: @kinds

  @doc "The fixed guess, used without evals at two efforts: `%{kind => level}`."
  def guess, do: @guess

  @doc """
  The effort for `model` on requests of `kind`, from `runs` (newest first, as
  `Whittle.Eval.Store.runs/1` gives them), told as `engine` says:
  `%{"for" => model, "effort" => level, "from" => "evals" | "guess",
  "measured" => [%{"level", "passed", "attempts", "tokens", "ms"}]}`, the
  efforts that count, lowest first, `tokens` and `ms` each answer's average,
  where measured.
  """
  def pick(model, kind, runs, engine) do
    suites = suites(kind)
    measured = if model, do: measured(model, suites, runs, engine), else: []

    {level, from} =
      case measured do
        [_, _ | _] -> {chosen(measured, length(suites)), "evals"}
        _ -> {@guess[kind], "guess"}
      end

    %{"for" => model, "effort" => level, "from" => from, "measured" => measured}
  end

  defp suites(kind), do: Enum.find_value(@kinds, [], fn {k, s} -> k == kind && s end)

  # The lowest effort within one failed attempt per suite of the best; on a tie, the lower.
  defp chosen(measured, k) do
    best = measured |> Enum.map(&rate/1) |> Enum.max()
    Enum.find(measured, &(rate(&1) >= best - k / &1["attempts"]))["level"]
  end

  defp rate(%{"passed" => p, "attempts" => n}), do: p / n

  @doc """
  What `model` was measured at for `suites`, an entry per effort that has all
  of them, lowest first, as `pick/4` gives them.
  """
  def measured(model, suites, runs, engine) do
    mine = Enum.filter(runs, &(&1.model == model and is_binary(&1.opts["effort"]) and Effort.level?(&1.opts["effort"])))

    mine
    |> groups(engine)
    |> Enum.flat_map(fn {level, group} ->
      results =
        for suite <- suites,
            run <- [Enum.find(group, &has?(&1, suite))],
            run != nil,
            do: Enum.filter(run.results, &(&1.suite == suite and not &1[:with_skill]))

      if length(results) == length(suites) do
        results = List.flatten(results)

        [
          %{
            "level" => level,
            "passed" => Enum.count(results, & &1.pass),
            "attempts" => length(results),
            "tokens" => average(results, "tokens"),
            "ms" => average(results, "ms")
          }
        ]
      else
        []
      end
    end)
    |> Enum.sort_by(&Effort.rank(&1["level"]))
  end

  # The runs by effort, newest first in each, levels sent the same way together, each named by
  # the lowest level any of them is sent as.
  defp groups(runs, engine) do
    runs
    |> Enum.reduce([], fn run, groups ->
      level = run.opts["effort"]

      case Enum.find_index(groups, fn {levels, _} -> Enum.any?(levels, &(&1 == level or Effort.same?(engine, &1, level))) end) do
        nil -> groups ++ [{[level], [run]}]
        i -> List.update_at(groups, i, fn {levels, rs} -> {Enum.uniq(levels ++ [level]), rs ++ [run]} end)
      end
    end)
    |> Enum.map(fn {levels, rs} -> {levels |> Enum.map(&sent(engine, &1)) |> Enum.min_by(&Effort.rank/1), rs} end)
  end

  # The level it's sent as, for a model with levels; else as it is.
  defp sent(engine, level) do
    case Effort.way(engine) do
      {:levels, levels} -> Effort.nearest(level, levels)
      _ -> level
    end
  end

  defp has?(run, suite), do: Enum.any?(run.results, &(&1.suite == suite and not &1[:with_skill]))

  defp average(results, key) do
    case for(r <- results, is_number(r.metrics[key]), do: r.metrics[key]) do
      [] -> nil
      values -> round(Enum.sum(values) / length(values))
    end
  end

  @doc """
  The labels taught with, by kind: the large model right for it among
  `offered` (`Whittle.Large.Choice.pick/2`), as `"model"`, nil for the
  default, and the effort `pick/4` gives for that model, or the default when
  none is chosen. Options, for tests: `:runs`, `:default`, the default
  model's name, and `:engine`, given a name, gives its engine.
  """
  def labels(offered \\ nil, opts \\ []) do
    offered = offered || Choice.offered()
    runs = Keyword.get_lazy(opts, :runs, &runs/0)
    default = Keyword.get_lazy(opts, :default, &Teacher.default/0)
    engine = opts[:engine] || (&Teacher.engine/1)

    Map.new(@kinds, fn {kind, _} ->
      chosen = if offered != [], do: Choice.pick(kind, offered)
      model = chosen || default
      {kind, Map.put(pick(model, kind, runs, model && engine.(model)), "model", chosen)}
    end)
  rescue
    _ ->
      Map.new(@kinds, fn {kind, _} ->
        {kind, %{"for" => nil, "effort" => @guess[kind], "from" => "guess", "measured" => [], "model" => nil}}
      end)
  end

  @doc """
  Every finished run kept, newest first, read again only once evals.db
  changes. With no evals.db yet, none, and it isn't made.
  """
  def runs do
    if File.exists?(Store.file()) do
      key = {Store.file(), Store.stamp()}

      case :persistent_term.get(__MODULE__, nil) do
        {^key, runs} ->
          runs

        _ ->
          runs = Store.runs(@runs) |> Enum.filter(& &1.finished)
          :persistent_term.put(__MODULE__, {key, runs})
          runs
      end
    else
      []
    end
  end

  @doc """
  What `hand_to_large`'s `effort` says, from the evals in `labels`, such as
  "How much the large model thinks first. By the evals here, glimmer: low for
  long tool work, low for a quick answer; low did as well as medium, with 41%
  of the tokens. Leave it out for its default." Nil when no label came from
  the evals, for the wording without them.
  """
  def said(labels) do
    from = for {kind, _} <- @kinds, l = labels[kind], l["from"] == "evals", do: {kind, l}

    case from do
      [] ->
        nil

      from ->
        lines =
          from
          |> Enum.group_by(fn {_, l} -> l["for"] end)
          |> Enum.sort()
          |> Enum.map_join(" ", fn {model, ls} ->
            levels = Enum.map_join(ls, ", ", fn {kind, l} -> "#{l["effort"]} for #{for_said(kind)}" end)
            {_, l} = List.keyfind(ls, "tools", 0) || hd(ls)
            compared = compared(l)
            "#{model}: #{levels}#{if compared, do: "; " <> compared}."
          end)

        "How much the large model thinks first. By the evals here, #{lines} Leave it out for its default."
    end
  end

  defp for_said("tools"), do: "long tool work"
  defp for_said("quick"), do: "a quick answer"

  # How the effort picked did against the others measured.
  defp compared(%{"effort" => level, "measured" => measured}) do
    at = Enum.find(measured, &(&1["level"] == level))
    {lower, higher} = measured |> Enum.reject(&(&1 == at)) |> Enum.split_with(&(Effort.rank(&1["level"]) < Effort.rank(level)))

    as_well =
      if higher != [] do
        top = List.last(higher)

        share =
          if at["tokens"] && top["tokens"] && top["tokens"] > 0,
            do: ", with #{round(100 * at["tokens"] / top["tokens"])}% of the tokens"

        "#{level} did as well as #{Enum.map_join(higher, " and ", & &1["level"])}#{share}"
      end

    better = if lower != [], do: "#{level} did better than #{Enum.map_join(lower, " and ", & &1["level"])}"
    [better, as_well] |> Enum.reject(&is_nil/1) |> Enum.join(", and ") |> then(&if(&1 == "", do: nil, else: &1))
  end

  @doc """
  Where the labels came from, in a line, such as "the evals, glimmer at low
  and medium: low for long tool work, low for a quick answer", or the guess.
  """
  def source(labels) do
    parts =
      for {kind, _} <- @kinds, l = labels[kind] do
        if l["from"] == "evals",
          do:
            "#{l["effort"]} for #{for_said(kind)} (#{l["for"]}, evals at #{Enum.map_join(l["measured"], " and ", & &1["level"])})",
          else: "#{l["effort"]} for #{for_said(kind)} (a fixed guess)"
      end

    guessed = for {kind, _} <- @kinds, labels[kind]["from"] != "evals", uniq: true, do: labels[kind]["for"] || "NAME"

    hint =
      if guessed != [],
        do: ". To learn it from evals: whittle eval #{Enum.join(guessed, ", ")} --effort LEVEL, at two levels",
        else: ""

    Enum.join(parts, ", ") <> hint
  end

  @doc """
  The measured entry in a `label` for `level`, as `engine` sends it, if that
  effort was measured: `%{"level", "passed", "attempts", "tokens", "ms"}`.
  """
  def at(%{"measured" => measured}, level, engine) when is_binary(level) do
    Enum.find(measured, &(&1["level"] == level or Effort.same?(engine, &1["level"], level)))
  end

  def at(_, _, _), do: nil
end
