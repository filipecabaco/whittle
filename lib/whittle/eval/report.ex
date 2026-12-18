defmodule Whittle.Eval.Report do
  @moduledoc """
  What `whittle eval` says: a run, the latest runs, and two models side by
  side, as text or, for other programs, as maps to encode as JSON.

  A case's numbers are the median of its attempts that passed.
  """

  @doc "How a case went, from its attempts: `%{suite, name, passed, attempts, metrics, detail}`."
  def case_summary(suite, name, tried) do
    passed = Enum.filter(tried, & &1.pass)
    failed = Enum.find(tried, &(not &1.pass))

    %{
      suite: suite,
      name: name,
      passed: length(passed),
      attempts: length(tried),
      metrics: medians(Enum.map(if(passed == [], do: tried, else: passed), & &1.metrics)),
      detail: failed && failed.detail
    }
  end

  defp medians(all) do
    keys = all |> Enum.flat_map(&Map.keys/1) |> Enum.uniq()

    Map.new(keys, fn k ->
      values = for m <- all, is_map_key(m, k), do: m[k]

      if Enum.all?(values, &is_number/1),
        do: {k, median(values)},
        else: {k, hd(values)}
    end)
  end

  defp median(values) do
    sorted = Enum.sort(values)
    n = length(sorted)
    m = if rem(n, 2) == 1, do: Enum.at(sorted, div(n, 2)), else: (Enum.at(sorted, div(n, 2) - 1) + Enum.at(sorted, div(n, 2))) / 2
    if is_float(m), do: Float.round(m, 1), else: m
  end

  @doc "A run, with each suite and case summed up."
  def summary(run) do
    by_suite = Enum.group_by(run.results, & &1.suite)
    order = Enum.uniq((run.opts["suites"] || []) ++ Enum.map(run.results, & &1.suite))

    suites =
      for suite <- order, rs = by_suite[suite], rs != nil do
        cases =
          for name <- rs |> Enum.map(& &1.name) |> Enum.uniq(),
              do: case_summary(suite, name, Enum.filter(rs, &(&1.name == name)))

        %{
          name: suite,
          passed: Enum.sum(Enum.map(cases, & &1.passed)),
          attempts: Enum.sum(Enum.map(cases, & &1.attempts)),
          cases: cases
        }
      end

    run |> Map.delete(:results) |> Map.put(:suites, suites)
  end

  ## Text

  @doc "A case as it's done, for while it runs."
  def case_line(%{suite: suite} = c), do: "  #{String.pad_trailing(suite, 6)} #{line(c)}"

  defp line(%{suite: "speed"} = c) do
    said = if c.passed > 0, do: measured(c.name, c.metrics), else: "not measured: #{c.detail}"
    "#{String.pad_trailing(c.name, 14)} #{said}"
  end

  defp line(c) do
    wrong = if c.passed < c.attempts and c.detail, do: "  #{c.detail}", else: ""
    "#{String.pad_trailing(c.name, 22)} #{c.passed}/#{c.attempts}#{wrong}"
  end

  @doc "A speed case's numbers, in words."
  def measured(_, %{"peak_mb" => mb}), do: "peak #{round(mb)} MB, the server and what it started"

  def measured("load", %{"ms" => ms} = m),
    do: "#{secs(ms)} to the first answer#{if m["cold"] == false, do: " (it was already loaded)"}"

  def measured(_, %{"read_tps" => tps} = m),
    do:
      "#{tps(tps)} reading #{round(m["tokens"])} tokens#{if m["tokens_estimated"], do: " (about)"}, first token in #{secs(m["ttft_ms"])}"

  def measured(_, %{"write_tps" => tps} = m) do
    drafts = if m["draft_accepted"], do: ", #{round(m["draft_accepted"] * 100)}% of drafted tokens kept", else: ""
    "#{tps(tps)} writing #{round(m["tokens"])} tokens, first token in #{secs(m["ttft_ms"])}#{drafts}"
  end

  def measured(_, _), do: "measured"

  # The number that matters, short, for side by side.
  defp brief(_, %{"peak_mb" => mb}), do: "#{round(mb)} MB"
  defp brief("load", %{"ms" => ms} = m), do: "#{secs(ms)}#{if m["cold"] == false, do: " (loaded)"}"
  defp brief(_, %{"read_tps" => tps}), do: tps(tps)
  defp brief(_, %{"write_tps" => tps}), do: tps(tps)
  defp brief(_, _), do: "-"

  defp tps(n), do: :erlang.float_to_binary(n / 1, decimals: 1) <> " tok/s"

  defp secs(nil), do: "?"
  defp secs(ms), do: "#{Float.round(ms / 1000, 1)} s"

  @doc "A run, as `whittle eval NAME` says it once it's done."
  def said(run) do
    s = summary(run)

    suites =
      for suite <- s.suites do
        head = if suite.name == "speed", do: "speed", else: "#{suite.name}: #{rate(suite)}"
        Enum.join([head | Enum.map(suite.cases, &("  " <> line(&1)))], "\n")
      end

    Enum.join([about(s) | suites] ++ ["Compare with another: whittle eval compare #{s.model} OTHER"], "\n\n")
  end

  defp about(s) do
    sampled = if t = s.opts["temperature"], do: "at temperature #{t}", else: "as the server samples by default"

    "#{s.model}, run #{s.id}: #{s.engine["said"]}\n" <>
      "On #{device(s.device)}, with Whittle #{s.whittle}. Each case #{s.opts["repeat"]} times, #{sampled}." <>
      if(s.finished, do: "", else: "\nIt was stopped before it finished.")
  end

  defp device(d) do
    [d["chip"], d["memory_gb"] && "#{d["memory_gb"]} GB", d["macos"] && "macOS #{d["macos"]}"]
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> "an unknown Mac"
      parts -> Enum.join(parts, ", ")
    end
  end

  defp rate(%{attempts: 0}), do: "nothing ran"
  defp rate(s), do: "#{s.passed} of #{s.attempts} passed (#{pct(s)})"
  defp pct(%{attempts: 0}), do: "-"
  defp pct(s), do: "#{round(s.passed / s.attempts * 100)}%"

  @doc "The latest runs, for --json: each one's suites, without their cases."
  def listed(runs) do
    for run <- runs do
      s = summary(run)
      %{s | suites: Enum.map(s.suites, &Map.take(&1, [:name, :passed, :attempts]))}
    end
  end

  @doc "The latest runs, a line each."
  def list([]), do: "No model has been evaluated yet. Try: whittle eval NAME (whittle large lists them)"

  def list(runs) do
    lines =
      for run <- runs do
        s = summary(run)

        suites =
          Enum.map_join(s.suites, " · ", fn
            %{name: "speed", cases: cases} ->
              case Enum.find(cases, &(&1.metrics["write_tps"] && &1.passed > 0)) do
                nil -> "speed"
                c -> "writes #{tps(c.metrics["write_tps"])}"
              end

            suite ->
              "#{suite.name} #{pct(suite)}"
          end)

        stopped = if s.finished, do: "", else: " (stopped)"
        "  #{String.pad_leading("#{s.id}", 4)}  #{String.pad_trailing(s.model, 12)} #{when_(s.started)}  #{suites}#{stopped}"
      end

    Enum.join(["Latest runs. whittle eval compare A B puts two models side by side." | lines], "\n")
  end

  defp when_(at) do
    {{y, mo, d}, {h, mi, _}} = :calendar.system_time_to_local_time(at, :second)
    "#{y}-#{pad(mo)}-#{pad(d)} #{pad(h)}:#{pad(mi)}"
  end

  defp pad(n), do: String.pad_leading("#{n}", 2, "0")

  @doc "The latest run of each of two models, side by side."
  def compare(ra, rb) do
    {a, b} = {summary(ra), summary(rb)}
    names = Enum.uniq(Enum.map(a.suites, & &1.name) ++ Enum.map(b.suites, & &1.name))
    row = fn label, x, y -> String.pad_trailing(label, 24) <> String.pad_trailing(x, 24) <> y end

    rows =
      for name <- names do
        {sa, sb} = {Enum.find(a.suites, &(&1.name == name)), Enum.find(b.suites, &(&1.name == name))}
        cases = Enum.uniq(Enum.map((sa && sa.cases) || [], & &1.name) ++ Enum.map((sb && sb.cases) || [], & &1.name))
        head = if name == "speed", do: row.(name, "", ""), else: row.(name, total(sa), total(sb))

        lines =
          for c <- cases do
            {ca, cb} = {cased(sa, c), cased(sb, c)}
            row.("  " <> c, shown(name, ca), shown(name, cb))
          end

        Enum.join([head | lines], "\n")
      end

    same =
      if a.device == b.device,
        do: "Both on #{device(a.device)}.",
        else: "#{a.model} on #{device(a.device)}; #{b.model} on #{device(b.device)}."

    Enum.join(
      [row.("", "#{a.model} (run #{a.id})", "#{b.model} (run #{b.id})") | rows] ++
        [same <> " Each case's numbers are the median of its attempts that passed."],
      "\n"
    )
  end

  defp total(nil), do: "-"
  defp total(s), do: "#{s.passed}/#{s.attempts} (#{pct(s)})"

  defp cased(nil, _), do: nil
  defp cased(s, name), do: Enum.find(s.cases, &(&1.name == name))

  defp shown(_, nil), do: "-"
  defp shown("speed", %{passed: 0}), do: "not measured"
  defp shown("speed", c), do: brief(c.name, c.metrics)
  defp shown(_, c), do: "#{c.passed}/#{c.attempts}"
end
