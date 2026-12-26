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
    if is_float(m), do: Float.round(m, 3), else: m
  end

  @doc """
  A run, with each suite and case summed up. In a run with a skill, a suite's
  attempts with it are a suite of their own after it, `SUITE+SKILL`, with
  `with_skill` true and `of` the suite's name, so they're never mixed up.
  """
  def summary(run) do
    by_suite = Enum.group_by(run.results, &{&1.suite, &1[:with_skill] == true})
    order = Enum.uniq((run.opts["suites"] || []) ++ Enum.map(run.results, & &1.suite))

    suites =
      for suite <- order, with? <- [false, true], rs = by_suite[{suite, with?}], rs != nil do
        cases =
          for name <- rs |> Enum.map(& &1.name) |> Enum.uniq(),
              do: case_summary(suite, name, Enum.filter(rs, &(&1.name == name)))

        %{
          name: if(with?, do: "#{suite}+#{run.opts["skill"] || "skill"}", else: suite),
          of: suite,
          with_skill: with?,
          passed: Enum.sum(Enum.map(cases, & &1.passed)),
          attempts: Enum.sum(Enum.map(cases, & &1.attempts)),
          cases: cases
        }
      end

    run |> Map.delete(:results) |> Map.put(:suites, suites)
  end

  @doc """
  A run with a skill, each suite's cases without it and with it: `%{suite,
  skill, cases: [%{name, without, with, attempts}], without, with, helped,
  hurt, unsuited}`. A case counts as passed when most of its attempts
  passed. It helped on a case that passed more often with it, and hurt on one
  that passed less often. `unsuited` is how many cases got none of the skill:
  no part of it was close enough to what they asked. Empty for a run without one.
  """
  def skilled(%{suites: suites, opts: opts}) do
    for %{with_skill: true, of: of} = w <- suites, o = Enum.find(suites, &(&1.of == of and not &1.with_skill)) do
      cases =
        for c <- o.cases, wc = Enum.find(w.cases, &(&1.name == c.name)) do
          %{name: c.name, without: c.passed, with: wc.passed, attempts: c.attempts, unsuited: wc.metrics["skill"] == nil}
        end

      most = fn n, of -> n * 2 > of end

      %{
        suite: of,
        skill: opts["skill"],
        cases: cases,
        of: length(cases),
        without: Enum.count(cases, &most.(&1.without, &1.attempts)),
        with: Enum.count(cases, &most.(&1.with, &1.attempts)),
        helped: Enum.count(cases, &(&1.with > &1.without)),
        hurt: Enum.count(cases, &(&1.with < &1.without)),
        unsuited: Enum.count(cases, & &1.unsuited)
      }
    end
  end

  @doc "What `skilled/1` found, in words."
  def skilled_said(ab) do
    Enum.map_join(ab, "\n\n", fn s ->
      head =
        "#{s.suite}, with the skill #{s.skill} #{s.with}/#{s.of}, without #{s.without}/#{s.of}: " <>
          "it helped on #{plural(s.helped, "case")}, hurt on #{s.hurt}"

      rows =
        for c <- s.cases do
          diff = c.with - c.without
          diff = if diff > 0, do: "+#{diff}", else: "#{diff}"
          none = if c.unsuited, do: "  (no part of the skill suited it)", else: ""
          "  #{String.pad_trailing(c.name, 22)} without #{c.without}/#{c.attempts}, with #{c.with}/#{c.attempts}  #{diff}#{none}"
        end

      unsuited =
        if s.unsuited > 0,
          do: [
            "#{plural(s.unsuited, "case")} got none of the skill, so asked the same both ways: no part of it was close enough to what they asked."
          ],
          else: []

      Enum.join([head <> "." | rows] ++ unsuited, "\n")
    end) <> "\nA case counts as passed when most of its attempts passed."
  end

  defp plural(1, word), do: "1 #{word}"
  defp plural(n, word), do: "#{n} #{word}s"

  ## Text

  @doc "A case as it's done, for while it runs."
  def case_line(%{suite: suite, with_skill: true} = c),
    do: "  #{String.pad_trailing(suite, 6)} #{line(%{c | name: c.name <> " +skill"})}"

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

    ab = if s.opts["skill"], do: [skilled_said(skilled(s))], else: []
    Enum.join([about(s) | suites] ++ ab ++ ["Compare with another: whittle eval compare #{s.model} OTHER"], "\n\n")
  end

  defp about(s) do
    sampled = if t = s.opts["temperature"], do: "at temperature #{t}", else: "as the server samples by default"

    "#{s.model}, run #{s.id}: #{s.engine["said"]}\n" <>
      "On #{device(s.device)}, with Whittle #{s.whittle}. Each case #{s.opts["repeat"]} times, #{sampled}#{effort(s.opts)}." <>
      if(s.opts["skill"], do: "\nEach case asked without the skill #{s.opts["skill"]}, then with it.", else: "") <>
      if(s.finished, do: "", else: "\nIt was stopped before it finished.")
  end

  # How much it was asked to think first. Runs from before it was kept don't say.
  defp effort(%{"effort" => level}) when is_binary(level), do: ", thinking first at effort #{level}"
  defp effort(_), do: ""

  @doc """
  A run's effort, short, as `list/1` and `compare/2` show it: \"effort low\", or nil
  for a run from before it was kept.
  """
  def effort_tag(%{"effort" => level}) when is_binary(level), do: "effort #{level}"
  def effort_tag(_), do: nil

  @doc "The Mac a run was on, in words: its chip, memory and macOS version, as far as they're known."
  def device(d) do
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
        tag = if t = effort_tag(s.opts), do: " (#{t})", else: ""

        "  #{String.pad_leading("#{s.id}", 4)}  #{String.pad_trailing(s.model, 12)} #{started(s.started)}  #{suites}#{tag}#{stopped}"
      end

    Enum.join(["Latest runs. whittle eval compare A B puts two models side by side." | lines], "\n")
  end

  @doc "When a run started, on this Mac's clock: year, month, day, hour and minute."
  def started(at) do
    {{y, mo, d}, {h, mi, _}} = :calendar.system_time_to_local_time(at, :second)
    "#{y}-#{pad(mo)}-#{pad(d)} #{pad(h)}:#{pad(mi)}"
  end

  defp pad(n), do: String.pad_leading("#{n}", 2, "0")

  @doc """
  A run summed up, as `summary/1` has it, with each case's attempts in order
  as `tried`, each `%{attempt, pass, detail, metrics}`, to see why one failed.
  """
  def detailed(run) do
    s = summary(run)

    suites =
      for suite <- s.suites do
        cases =
          for c <- suite.cases do
            tried =
              for r <- run.results,
                  r.suite == suite.of and r.name == c.name and r[:with_skill] == true == suite.with_skill,
                  do: Map.take(r, [:attempt, :pass, :detail, :metrics])

            Map.put(c, :tried, tried)
          end

        %{suite | cases: cases}
      end

    %{s | suites: suites}
  end

  @doc """
  A summary's numbers to set beside another's, as `compare/2` does: each
  suite's pass rate, then each speed case's number, and, from writing, the time
  to the first token and the share of drafted tokens kept, if any were, after
  it. Each is
  `%{suite, key, label, value, said, better}`: `value` is the number to compare,
  nil if there's none to (not measured, or a load time with it already loaded),
  and `better` is `:higher` or `:lower`.
  """
  def figures(%{suites: suites}) do
    Enum.flat_map(suites, fn
      %{name: "speed", cases: cases} ->
        written = Enum.find(cases, &(&1.passed > 0 and is_number(&1.metrics["write_tps"])))
        Enum.flat_map(cases, &[speed_figure(&1) | if(&1 == written, do: written_figures(&1.metrics), else: [])])

      suite ->
        value = if suite.attempts > 0, do: suite.passed / suite.attempts
        [%{suite: suite.name, key: suite.name, label: suite.name, value: value, said: total(suite), better: :higher}]
    end)
  end

  defp speed_figure(c) do
    {value, better} =
      case c.metrics do
        _ when c.passed == 0 -> {nil, :higher}
        %{"peak_mb" => mb} -> {mb, :lower}
        %{"ms" => _, "cold" => false} -> {nil, :lower}
        %{"ms" => ms} -> {ms, :lower}
        %{"read_tps" => tps} -> {tps, :higher}
        %{"write_tps" => tps} -> {tps, :higher}
        _ -> {nil, :higher}
      end

    %{suite: "speed", key: c.name, label: c.name, value: value, said: shown("speed", c), better: better}
  end

  defp written_figures(m) do
    first = %{
      suite: "speed",
      key: "first token",
      label: "first token",
      value: m["ttft_ms"],
      said: secs(m["ttft_ms"]),
      better: :lower
    }

    drafts =
      if is_number(m["draft_accepted"]),
        do: [
          %{
            suite: "speed",
            key: "drafts kept",
            label: "drafts kept",
            value: m["draft_accepted"],
            said: "#{round(m["draft_accepted"] * 100)}%",
            better: :higher
          }
        ],
        else: []

    [first | drafts]
  end

  @doc """
  Whether two summaries' `suite` had the same cases: `%{suite, state, same, why}`.
  `state` is `:same`; `:differs`, with `same` the names of the cases that were
  the same in both, or nil if that isn't known; or `:unknown`, for a run from
  before what it was asked was kept. Nil if one of them didn't run it.
  """
  def alike(a, b, suite) do
    with %{} = sa <- Enum.find(a.suites, &(&1.name == suite)), %{} = sb <- Enum.find(b.suites, &(&1.name == suite)) do
      {ka, kb} = {get_in(a.opts, ["checks", sa.of]), get_in(b.opts, ["checks", sb.of])}
      {na, nb} = {names(sa), names(sb)}
      unkept = for {s, nil} <- [{a, ka}, {b, kb}], do: "#{suite_run(s, sa.of)}"

      cond do
        # A speed case that couldn't be measured isn't there, so its names say nothing.
        unkept != [] and suite != "speed" and na != nb ->
          %{suite: suite, state: :differs, same: nil, why: different(na, nb)}

        unkept != [] ->
          runs = Enum.join(Enum.uniq(unkept), " and ")

          %{
            suite: suite,
            state: :unknown,
            same: nil,
            why: "unknown whether the cases were the same, because #{runs} didn't keep what was asked"
          }

        ka["sha"] == kb["sha"] ->
          %{suite: suite, state: :same, same: na, why: nil}

        true ->
          same = for {name, sha} <- ka["cases"], kb["cases"][name] == sha, do: name
          all = map_size(Map.merge(ka["cases"], kb["cases"]))

          %{
            suite: suite,
            state: :differs,
            same: Enum.sort(same),
            why: "the suite changed: #{length(same)} of #{all} cases are the same in both"
          }
      end
    else
      _ -> nil
    end
  end

  defp different(a, b) when length(a) != length(b), do: "#{length(a)} cases and #{length(b)}, so they aren't the same suite"
  defp different(_, _), do: "their cases have different names, so they aren't the same suite"

  defp names(s), do: s.cases |> Enum.map(& &1.name) |> Enum.sort()

  # A row may be put together from several runs, each suite from its own.
  defp suite_run(s, suite), do: "run #{get_in(s, [:from, suite]) || s.id}"

  @doc "How each suite both ran compares, as `alike/3` says, with no suite only one of them ran."
  def likeness(a, b), do: for(s <- a.suites, l = alike(a, b, s.name), do: l)

  @doc "What to say of the suites that weren't the same in both, or aren't known to be, or nil."
  def likeness_note(a, b) do
    # Those with the same reason, such as runs from before it was kept, are said once.
    apart = for %{state: state} = l when state != :same <- likeness(a, b), do: l

    said =
      for [%{why: why} | _] = ls <- apart |> Enum.group_by(& &1.why) |> Map.values(),
          do: "#{Enum.map_join(ls, ", ", & &1.suite)}: #{why}."

    cond do
      apart == [] -> nil
      Enum.any?(apart, &(&1.state == :differs)) -> "Not like for like. " <> Enum.join(said, " ")
      true -> Enum.join(said, " ")
    end
  end

  # A suite's totals over only the cases that were the same in both, when that's known and some weren't.
  defp only(s, %{state: :differs, same: [_ | _] = same}) do
    cases = Enum.filter(s.cases, &(&1.name in same))
    %{s | cases: cases, passed: Enum.sum_by(cases, & &1.passed), attempts: Enum.sum_by(cases, & &1.attempts)}
  end

  defp only(s, _), do: s

  @doc """
  Two summaries, each suite that changed between them cut to the cases that
  were the same in both, where that's known, so their pass rates can be set
  side by side.
  """
  def matched(a, b) do
    by = Map.new(likeness(a, b), &{&1.suite, &1})
    cut = fn s -> %{s | suites: for(x <- s.suites, do: if(x.name == "speed", do: x, else: only(x, by[x.name])))} end
    {cut.(a), cut.(b)}
  end

  @doc "The latest run of each of two models, side by side."
  def compare(ra, rb) do
    {a, b} = {summary(ra), summary(rb)}
    names = Enum.uniq(Enum.map(a.suites, & &1.name) ++ Enum.map(b.suites, & &1.name))
    alike = Map.new(likeness(a, b), &{&1.suite, &1})
    row = fn label, x, y -> String.pad_trailing(label, 24) <> String.pad_trailing(x, 24) <> y end

    rows =
      for name <- names do
        {sa, sb} = {Enum.find(a.suites, &(&1.name == name)), Enum.find(b.suites, &(&1.name == name))}
        cases = Enum.uniq(Enum.map((sa && sa.cases) || [], & &1.name) ++ Enum.map((sb && sb.cases) || [], & &1.name))
        like = alike[name]

        head =
          if name == "speed", do: row.(name, "", ""), else: row.(name, total(sa && only(sa, like)), total(sb && only(sb, like)))

        why =
          if like && like.why,
            do: ["  (#{like.why}#{if name != "speed" and like.same not in [nil, []], do: ", and only those are in the totals"})"],
            else: []

        lines =
          for c <- cases do
            {ca, cb} = {cased(sa, c), cased(sb, c)}

            changed =
              if name != "speed" and ca != nil and cb != nil and is_list(like.same) and c not in like.same,
                do: "  (changed)",
                else: ""

            row.("  " <> c, shown(name, ca), shown(name, cb)) <> changed
          end

        Enum.join([head | why] ++ lines, "\n")
      end

    efforts = if note = efforts_note(a.opts, b.opts), do: " " <> note, else: ""

    same =
      if a.device == b.device,
        do: "Both on #{device(a.device)}.",
        else: "#{a.model} on #{device(a.device)}; #{b.model} on #{device(b.device)}."

    Enum.join(
      [row.("", "#{a.model} (run #{a.id})", "#{b.model} (run #{b.id})")] ++
        efforts_row(row, a, b) ++
        rows ++
        [same <> efforts <> " Each case's numbers are the median of its attempts that passed."],
      "\n"
    )
  end

  @doc "What to say when two runs, by their `opts`, thought first at different efforts, or nil when they didn't."
  def efforts_note(a, b) do
    if effort_tag(a) != effort_tag(b),
      do:
        "They thought first at different efforts (#{effort_tag(a) || "not kept"} and #{effort_tag(b) || "not kept"}), so their numbers aren't like for like."
  end

  defp efforts_row(row, a, b) do
    case {effort_tag(a.opts), effort_tag(b.opts)} do
      {nil, nil} -> []
      {x, y} -> [row.("", x || "effort not kept", y || "effort not kept")]
    end
  end

  defp total(nil), do: "not run"
  defp total(s), do: "#{s.passed}/#{s.attempts} (#{pct(s)})"

  defp cased(nil, _), do: nil
  defp cased(s, name), do: Enum.find(s.cases, &(&1.name == name))

  defp shown("speed", nil), do: "not measured"
  defp shown(_, nil), do: "not asked"
  defp shown("speed", %{passed: 0}), do: "not measured"
  defp shown("speed", c), do: brief(c.name, c.metrics)
  defp shown(_, c), do: "#{c.passed}/#{c.attempts}"
end
