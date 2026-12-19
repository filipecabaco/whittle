defmodule Whittle.Large.Choice do
  @moduledoc """
  Which large model the orchestrator may hand a task to, when there are two
  or more: each described in a line it can choose by, made the same way every
  time from what's kept on this Mac, never asked of a model:

    * what its recipe says it's for, if it came from one (`Whittle.Large.about/1`)
    * its latest eval numbers, if it has any (`whittle eval`, in evals.db): how
      many attempts passed in each of Whittle's suites, the median tok/s it
      read and wrote at, and the most memory its server took. Those taken at
      the effort it answers at (`Whittle.Large.Effort.default/1`) count
      first; with none, the newest, and the effort they were taken at, as
      "(at xhigh)"

  Such as "glimmer: tool calls 42/42, JSON 18/18, refs 24/33, reads ~320
  tok/s, writes ~29 tok/s, 19 GB". What isn't known is left out.

  Leaving the choice out, or naming a model that isn't one, means the default.
  The choice is only made where the default would have been used (see
  `Whittle.Orchestrator`).

  `pick/2` says which is right for what a request needs, by the same numbers,
  for `whittle orchestrator score` and for teaching: `"tools"`, a long
  tool-heavy coding or agent task, goes to the one that did best on tool
  calls; `"quick"`, a quick rewrite or short answer, to the faster reader.
  """
  alias Whittle.{Large, Teacher}
  alias Whittle.Large.Effort
  alias Whittle.Eval.{Report, Store}

  @suites [{"tools", "tool calls"}, {"json", "JSON"}, {"refs", "refs"}]
  @runs 200

  @doc """
  The large models offered, each `%{name, default, about, evals, said}`, by
  name: none unless there are two or more. `evals` is as `evals/3` gives it.
  Options: `:all`, as `Whittle.Teacher.all/0` gives them, `:default`, and
  `:runs`, the eval runs, as `Whittle.Eval.Store.runs/1` gives them, for tests.
  """
  def offered(opts \\ []) do
    all = Keyword.get_lazy(opts, :all, &Teacher.all/0)
    names = all |> Map.keys() |> Enum.sort()

    if length(names) < 2 do
      []
    else
      default = Keyword.get_lazy(opts, :default, &Teacher.default/0)
      runs = Keyword.get_lazy(opts, :runs, &runs/0)

      for name <- names do
        m = %{name: name, default: name == default, about: Large.about(name), evals: evals(name, runs, all[name])}
        Map.put(m, :said, said(m))
      end
    end
  rescue
    _ -> []
  end

  # Every finished run kept, newest first. With no evals.db yet, none, and it isn't made.
  defp runs do
    if File.exists?(Store.file()), do: Store.runs(@runs) |> Enum.filter(& &1.finished), else: []
  end

  @doc """
  The latest numbers for the large model called `name`, from `runs` (newest
  first): each suite of Whittle's from the newest run that has it, as
  `{passed, attempts}`, without a skill, and `"read"` and `"write"`, the
  median tok/s of its reading and writing cases, and `"memory_mb"`, the most
  memory its server took, from the newest run that measured speed.

  Given its `engine`, only the runs at the effort it answers at count, if
  there are any. If not, all do, and `"effort"` says the efforts those used
  were at, as far as they were kept.
  """
  def evals(name, runs, engine \\ nil) do
    mine = Enum.filter(runs, &(&1.model == name))
    level = engine && Effort.default(engine)
    at = if level, do: Enum.filter(mine, &Effort.same?(engine, &1.opts["effort"], level)), else: []
    from = if at == [], do: mine, else: at

    picked = for {suite, _} <- @suites, run <- [Enum.find(from, &has?(&1, suite))], run != nil, do: {suite, run}

    suites =
      Map.new(picked, fn {suite, run} ->
        results = Enum.filter(run.results, &(&1.suite == suite and not &1[:with_skill]))
        {suite, {Enum.count(results, & &1.pass), length(results)}}
      end)

    measured = Enum.find(from, &has?(&1, "speed"))
    numbers = if measured, do: Map.merge(suites, speed(measured)), else: suites
    used = Enum.map(picked, &elem(&1, 1)) ++ List.wrap(measured)

    case used |> Enum.map(& &1.opts["effort"]) |> Enum.reject(&is_nil/1) |> Enum.uniq() do
      efforts when level != nil and at == [] and efforts != [] -> Map.put(numbers, "effort", Enum.join(efforts, ", "))
      _ -> numbers
    end
  end

  defp has?(run, suite), do: Enum.any?(run.results, &(&1.suite == suite and not &1[:with_skill]))

  defp speed(run) do
    cases = Enum.find(Report.summary(run).suites, &(&1.name == "speed")).cases
    measured = for c <- cases, c.passed > 0, do: c.metrics

    %{
      "read" => median(for m <- measured, is_number(m["read_tps"]), do: m["read_tps"]),
      "write" => median(for m <- measured, is_number(m["write_tps"]), do: m["write_tps"]),
      "memory_mb" => Enum.max(for(m <- measured, is_number(m["peak_mb"]), do: m["peak_mb"]), fn -> nil end)
    }
    |> Map.reject(fn {_, v} -> is_nil(v) end)
  end

  defp median([]), do: nil

  defp median(values) do
    sorted = Enum.sort(values)
    n = length(sorted)
    if rem(n, 2) == 1, do: Enum.at(sorted, div(n, 2)), else: (Enum.at(sorted, div(n, 2) - 1) + Enum.at(sorted, div(n, 2))) / 2
  end

  @doc """
  One model, in a line: its name, what it's for, and its numbers, such as
  "glimmer: tool calls 42/42, JSON 18/18, refs 24/33, reads ~320 tok/s,
  writes ~29 tok/s, 19 GB".
  """
  def said(%{name: name} = m) do
    e = m[:evals] || %{}

    numbers =
      for({suite, label} <- @suites, {p, n} <- [e[suite]], n > 0, do: "#{label} #{p}/#{n}") ++
        [
          e["read"] && "reads ~#{about(e["read"])} tok/s",
          e["write"] && "writes ~#{about(e["write"])} tok/s",
          e["memory_mb"] && "#{max(round(e["memory_mb"] / 1024), 1)} GB"
        ]

    numbers = Enum.join(Enum.reject(numbers, &is_nil/1), ", ")
    numbers = if numbers != "" and e["effort"], do: "#{numbers} (at #{e["effort"]})", else: numbers
    parts = Enum.reject([m[:about], numbers], &(&1 in [nil, ""]))
    default = if m[:default], do: " (the default)", else: ""

    case parts do
      [] -> name <> default
      parts -> "#{name}#{default}: " <> Enum.join(parts, "; ")
    end
  end

  # Two figures are enough to choose by: 316.6 is about 320, 28.6 about 29, 1623 about 1600.
  defp about(n) when n >= 10 do
    digits = n |> round() |> Integer.to_string() |> String.length()
    step = Integer.pow(10, max(digits - 2, 0))
    round(n / step) * step
  end

  defp about(n), do: Float.round(n / 1, 1)

  @doc """
  The name the orchestrator chose, from what it called `hand_to_large` with,
  if it's one of those `offered`; else nil, the default.
  """
  def chosen(name, offered) when is_binary(name), do: if(Enum.any?(offered, &(&1.name == name)), do: name)
  def chosen(_, _), do: nil

  @doc """
  The model right for what a request `needs`, among `offered`, by their eval
  numbers: `"tools"`, the best pass rate on tool calls, then refs, then JSON;
  `"quick"`, the fastest reader, then writer. Nil when fewer than two have the
  numbers to tell, or the best two are tied.
  """
  def pick(needs, offered) do
    keyed = for m <- offered, k = key(needs, m.evals || %{}), k != nil, do: {k, m.name}

    case Enum.sort_by(keyed, &elem(&1, 0), :desc) do
      [{a, name}, {b, _} | _] when a > b -> name
      _ -> nil
    end
  end

  defp key("tools", e) do
    if e["tools"], do: Enum.map(["tools", "refs", "json"], &rate(e[&1]))
  end

  defp key("quick", e), do: if(e["read"], do: [e["read"], e["write"] || 0])
  defp key(_, _), do: nil

  defp rate({p, n}) when n > 0, do: p / n
  defp rate(_), do: 0
end
