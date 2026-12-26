defmodule Whittle.Stats.Query do
  @moduledoc """
  What `whittle stats` and the screens show, from what `Whittle.Stats` kept.
  Each takes `opts`: `:days`, how far back (7 unless said), `:model`, only
  that model's, and `:file`, for tests. Each is plain data, ready for JSON.

    * `models/1`: for each model, how many, how each came out, and how long
    * `sizes/1`: how many were answered here, at each size, and how many the
      large model took
    * `hours/1`: the busiest hours of the day, on this Mac's clock
    * `stages/1`: where the time went, by what was being done
    * `recent/1`: the last few requests, each with its steps
    * `retro/1`: missed and failed requests, by the model that might take them
    * `engines/1`: model servers loaded now, and what they did lately
    * `trainings/1`: each teaching
    * `summary/1`: all of the above, and the totals
    * `sessions/1`: each chat, or run of requests from one terminal, with what it took
    * `session/2`: one of those, each request with its steps against time

  A request sent straight to a large model is only in its session: there was
  nothing to decide, so it isn't counted with the rest.
  """
  alias Whittle.Stats
  alias Whittle.Stats.{Store, Timeline}

  @days 7

  @doc "All of it, as `whittle stats --json` gives it."
  def summary(opts \\ []) do
    read(opts, fn db, opts ->
      rows = rows(db, opts)

      %{
        days: opts[:days],
        model: opts[:model],
        recording: Stats.on?(Path.dirname(opts[:file])),
        kept_days: Stats.settings(Path.dirname(opts[:file])).days,
        total: length(rows),
        outcomes: outcomes(rows),
        median_ms: percentile(ms(rows), 0.5),
        p90_ms: percentile(ms(rows), 0.9),
        models: models_of(db, rows),
        sizes: sizes_of(rows),
        hours: hours_of(rows),
        stages: stages_of(db, rows),
        recent: recent_of(db, opts),
        retro: retro_of(rows, opts),
        engines: engines_of(db, opts),
        trainings: trainings_of(db, opts)
      }
    end)
  end

  def models(opts \\ []), do: read(opts, fn db, opts -> models_of(db, rows(db, opts)) end)
  def sizes(opts \\ []), do: read(opts, fn db, opts -> sizes_of(rows(db, opts)) end)
  def hours(opts \\ []), do: read(opts, fn db, opts -> hours_of(rows(db, opts)) end)
  def stages(opts \\ []), do: read(opts, fn db, opts -> stages_of(db, rows(db, opts)) end)
  def recent(opts \\ []), do: read(opts, &recent_of/2)
  def retro(opts \\ []), do: read(opts, fn db, opts -> retro_of(rows(db, opts), opts) end)
  def engines(opts \\ []), do: read(opts, &engines_of/2)
  def trainings(opts \\ []), do: read(opts, &trainings_of/2)

  defp read(opts, fun) do
    opts = Keyword.merge([days: @days, file: Stats.file(), limit: 10], opts)
    Store.open(opts[:file], &fun.(&1, opts))
  end

  defp since(opts, now \\ System.os_time(:second)), do: now - opts[:days] * 86_400

  # Every request in the window: few enough on one Mac to go through here.
  defp rows(db, opts) do
    {where, args} = where(opts)

    for [id, at, via, model, size, outcome, verified, ms, text] <-
          Store.all(db, "select id, at, via, model, size, outcome, verified, ms, text from requests where #{where}", args),
        do: %{id: id, at: at, via: via, model: model, size: size, outcome: outcome, verified: verified == 1, ms: ms, text: text}
  end

  defp where(opts) do
    if opts[:model],
      do: {"outcome != 'large' and at >= ? and model = ?", [since(opts), opts[:model]]},
      else: {"outcome != 'large' and at >= ?", [since(opts)]}
  end

  defp outcomes(rows), do: Map.new(Stats.outcomes(), fn o -> {o, Enum.count(rows, &(&1.outcome == o))} end)

  defp ms(rows), do: for(%{ms: ms} <- rows, is_integer(ms), do: ms)

  @doc "The value `p` of the way up `list` (nearest rank), or nil for none."
  def percentile([], _), do: nil

  def percentile(list, p) do
    sorted = Enum.sort(list)
    Enum.at(sorted, max(ceil(p * length(sorted)) - 1, 0))
  end

  # Most asked first. A request no small model took is under "none".
  defp models_of(db, rows) do
    feedback = feedback(db, Enum.map(rows, & &1.id))

    rows
    |> Enum.group_by(&(&1.model || "none"))
    |> Enum.map(fn {model, list} ->
      n = length(list)
      count = fn o -> Enum.count(list, &(&1.outcome == o)) end
      said = for r <- list, f <- Map.get(feedback, r.id, []), do: f
      # Handing on is the orchestrator's work, and all there is to do with what no small model takes:
      # neither did badly at those.
      tried = if model in ["orchestrator", "none"], do: n - count.("handed"), else: n

      %{
        model: model,
        requests: n,
        answered: count.("answered"),
        composed: count.("composed"),
        handed: count.("handed"),
        missed: count.("missed"),
        failed: count.("failed"),
        verified: Enum.count(list, & &1.verified),
        success_rate: rate(count.("answered") + count.("composed"), tried),
        handed_rate: rate(count.("handed") + count.("missed"), n),
        composed_rate: rate(count.("composed"), n),
        median_ms: percentile(ms(list), 0.5),
        p90_ms: percentile(ms(list), 0.9),
        good: Enum.count(said, & &1),
        bad: Enum.count(said, &(not &1))
      }
    end)
    |> Enum.sort_by(&{-&1.requests, &1.model})
  end

  defp feedback(_, []), do: %{}

  defp feedback(db, ids) do
    ids
    |> Enum.chunk_every(500)
    |> Enum.flat_map(fn chunk ->
      marks = Enum.map_join(chunk, ", ", fn _ -> "?" end)
      Store.all(db, "select request_id, good from feedback where request_id in (#{marks})", chunk)
    end)
    |> Enum.group_by(&hd/1, fn [_, good] -> good == 1 end)
  end

  defp rate(_, 0), do: nil
  defp rate(n, of), do: Float.round(n / of, 3)

  # Answered here, small, against what went on to the large model.
  defp sizes_of(rows) do
    here = Enum.filter(rows, &(&1.outcome in ["answered", "composed"]))
    large = Enum.count(rows, &(&1.outcome in ["handed", "missed"]))
    small = length(here)

    %{
      small: small,
      large: large,
      failed: Enum.count(rows, &(&1.outcome == "failed")),
      small_share: rate(small, small + large),
      by_size: here |> Enum.frequencies_by(&(&1.size || "unknown"))
    }
  end

  # Each hour of the day on this Mac's clock, busiest first, only those with any.
  defp hours_of(rows) do
    rows
    |> Enum.frequencies_by(&local_hour(&1.at))
    |> Enum.map(fn {hour, n} -> %{hour: hour, requests: n} end)
    |> Enum.sort_by(&{-&1.requests, &1.hour})
  end

  defp local_hour(at) do
    {{_, _, _}, {h, _, _}} = :calendar.universal_time_to_local_time(:calendar.gregorian_seconds_to_datetime(at + 62_167_219_200))
    h
  end

  @stages %{
    "decide" => "deciding",
    "think" => "medium model",
    "orchestrator" => "medium model",
    "try" => "small models",
    "run" => "small models",
    "specialist" => "small models",
    "memory" => "small models",
    "agents" => "agents",
    "agent" => "agents",
    "tool" => "tools",
    "you" => "waiting for you",
    "load" => "large model loading",
    "large_wait" => "large model, to its first words",
    "large_answer" => "large model answering",
    "large" => "large model answering"
  }

  # What isn't in a step: programs running outside a tool, and requests noted before steps were timed.
  @rest "the rest"

  # Where the time went: for each stage, all of it, in how many requests, and the median of those.
  defp stages_of(db, rows) do
    steps =
      rows
      |> Enum.map(& &1.id)
      |> Enum.chunk_every(500)
      |> Enum.reduce(%{}, &Map.merge(steps(db, &1), &2))

    rows
    |> Enum.flat_map(fn r ->
      timed =
        for {stage, ms} <- staged(Map.get(steps, r.id, [])), ms > 0, reduce: %{} do
          by -> Map.update(by, stage, ms, &(&1 + ms))
        end

      rest = (r.ms || 0) - Enum.sum(Map.values(timed))
      if rest > 0, do: [{@rest, rest} | Map.to_list(timed)], else: Map.to_list(timed)
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {stage, list} ->
      %{stage: stage, ms: Enum.sum(list), requests: length(list), median_ms: percentile(list, 0.5)}
    end)
    |> Enum.sort_by(&{-&1.ms, &1.stage})
  end

  # What's inside a step is part of its time, so only the outermost count, but for a tool that
  # waited for you to say yes: that isn't the tool's.
  defp staged(steps) do
    waited =
      for %{kind: "you", parent: p, ms: ms} when is_integer(p) and is_integer(ms) <- steps, reduce: %{} do
        by -> Map.update(by, p, ms, &(&1 + ms))
      end

    for %{ms: ms, parent: nil, stage: stage} = s when is_integer(ms) and stage != nil <- steps,
        part <- [{stage, ms - Map.get(waited, s.n, 0)}, {@stages["you"], Map.get(waited, s.n, 0)}],
        do: part
  end

  # The newest first, each with its steps and what the person said of it.
  defp recent_of(db, opts) do
    {where, args} = where(opts)

    requests =
      Store.all(
        db,
        "select id, ref, at, via, client, text, model, size, source, outcome, verified, ms, why from requests where #{where} order by at desc, id desc limit ?",
        args ++ [opts[:limit]]
      )

    ids = Enum.map(requests, &hd/1)
    steps = steps(db, ids)
    said = feedback(db, ids)

    for [id, ref, at, via, client, text, model, size, source, outcome, verified, ms, why] <- requests do
      %{
        id: id,
        ref: ref,
        at: at,
        via: via,
        client: client,
        text: text,
        model: model,
        size: size,
        source: source,
        outcome: outcome,
        verified: if(verified, do: verified == 1),
        ms: ms,
        why: why,
        steps: Map.get(steps, id, []),
        good: Enum.count(Map.get(said, id, []), & &1),
        bad: Enum.count(Map.get(said, id, []), &(not &1))
      }
    end
  end

  defp steps(_, []), do: %{}

  defp steps(db, ids) do
    marks = Enum.map_join(ids, ", ", fn _ -> "?" end)

    db
    |> Store.all(
      "select request_id, n, kind, model, size, outcome, checked, ms, error, parent, start_ms, tool, effort, tokens_in, tokens_out, tokens_cached from steps where request_id in (#{marks}) order by request_id, n",
      ids
    )
    |> Enum.group_by(&hd/1, fn [
                                 _,
                                 n,
                                 kind,
                                 model,
                                 size,
                                 outcome,
                                 checked,
                                 ms,
                                 error,
                                 parent,
                                 start_ms,
                                 tool,
                                 effort,
                                 read,
                                 wrote,
                                 had
                               ] ->
      %{
        n: n,
        kind: kind,
        stage: @stages[kind],
        model: model,
        size: size,
        outcome: outcome,
        checked: if(checked, do: checked == 1),
        ms: ms,
        error: error,
        parent: parent,
        start_ms: start_ms,
        tool: tool,
        effort: effort,
        tokens_in: read,
        tokens_out: wrote,
        tokens_cached: had
      }
    end)
  end

  ## Sessions

  # A terminal's requests are one session until nothing's asked for this long, in seconds.
  @apart 1_800

  @doc """
  The latest sessions, newest first: a chat, as its app calls it, or what one
  terminal asked with no more than half an hour between. A request that's part
  of neither is one of its own, and the same one asked again, as a widget that
  refreshes does, is listed once: the latest, with how many `times`. `id` is
  what `session/2` takes.
  """
  def sessions(opts \\ []) do
    read(Keyword.put_new(opts, :limit, 50), fn db, opts ->
      groups = db |> asked("at >= ?", [since(opts)]) |> grouped()
      times = Enum.frequencies_by(groups, &again/1)
      groups = groups |> Enum.uniq_by(&(again(&1) || hd(&1).id)) |> Enum.take(opts[:limit])
      steps = groups |> List.flatten() |> Enum.map(& &1.id) |> all_steps(db)
      Enum.map(groups, &Map.put(about(&1, steps), :times, if(key = again(&1), do: times[key], else: 1)))
    end)
  end

  # What makes a request on its own the same as another: who asked, and what. Nil for any other session.
  defp again([%{session: nil, terminal: nil, text: text} = r]) when text not in [nil, ""], do: {r.via, r.client, text}
  defp again(_), do: nil

  @doc """
  The session `id`: what `sessions/1` calls it, or the number or ref of any
  request in it; nil is the latest. It has what `sessions/1` gives, and its
  `requests`, oldest first, each with its `rows` against time and `hints` (see
  `Whittle.Stats.Timeline`). Nil if there's none.
  """
  def session(id, opts \\ []) do
    read(opts, fn db, _ ->
      with [_ | _] = group <- group(db, id) do
        steps = group |> Enum.map(& &1.id) |> all_steps(db)

        requests =
          for r <- group do
            r = r |> Map.drop([:session, :terminal]) |> Map.merge(Timeline.of(%{ms: r.ms, steps: Map.get(steps, r.id, [])}))
            Map.put(r, :hints, Timeline.hints(r))
          end

        group |> about(steps) |> Map.put(:requests, requests)
      else
        _ -> nil
      end
    end)
  end

  defp group(db, nil), do: db |> asked("1 = 1", []) |> grouped() |> List.first()

  defp group(db, id) do
    id = id |> to_string() |> String.trim() |> String.trim_leading("#")

    one =
      Enum.find_value(
        [
          {"session = ?", id},
          {"ref = ?", String.downcase(id)},
          {"id = ?", with({n, ""} <- Integer.parse(id), do: n, else: (_ -> -1))}
        ],
        fn {where, value} -> db |> asked(where, [value]) |> List.first() end
      )

    case one do
      nil ->
        nil

      %{session: s} when is_binary(s) ->
        asked(db, "session = ? and via = ?", [s, one.via])

      %{terminal: t} when is_binary(t) ->
        db |> asked("terminal = ? and session is null", [t]) |> grouped() |> Enum.find(&(one in &1))

      _ ->
        [one]
    end
  end

  # Requests, oldest first, but for those asked within another, which are a step of it.
  defp asked(db, where, args) do
    sql =
      "select id, ref, at, via, client, terminal, session, text, model, size, source, outcome, verified, ms, why from requests " <>
        "where via != 'imported' and within is null and #{where} order by at, id"

    for [id, ref, at, via, client, terminal, session, text, model, size, source, outcome, verified, ms, why] <-
          Store.all(db, sql, args) do
      %{
        id: id,
        ref: ref,
        at: at,
        via: via,
        client: client,
        terminal: terminal,
        session: session,
        text: text,
        model: model,
        size: size,
        source: source,
        outcome: outcome,
        verified: if(verified, do: verified == 1),
        ms: ms,
        why: why
      }
    end
  end

  # What was asked, on one line. A long one ends at a word, with "…", so it doesn't read as if that was all.
  @title 120
  defp titled(text) do
    line = text |> String.replace(~r/\s+/, " ") |> String.trim()

    if String.length(line) <= @title,
      do: line,
      else: (line |> String.slice(0, @title) |> String.replace(~r/ \S*\z/, "")) <> "…"
  end

  # Each session's requests, oldest first, the session asked last first.
  defp grouped(rows) do
    rows
    |> Enum.group_by(fn
      %{session: s, via: via} when is_binary(s) -> {:session, via, s}
      %{terminal: t} when is_binary(t) -> {:terminal, t}
      r -> {:alone, r.id}
    end)
    |> Enum.flat_map(fn
      {{:terminal, _}, list} ->
        Enum.chunk_while(
          list,
          [],
          fn
            r, [last | _] = chunk when r.at - last.at > @apart -> {:cont, Enum.reverse(chunk), [r]}
            r, chunk -> {:cont, [r | chunk]}
          end,
          &{:cont, Enum.reverse(&1), []}
        )

      {_, list} ->
        [list]
    end)
    |> Enum.sort_by(&with(r <- List.last(&1), do: {r.at, r.id}), :desc)
  end

  defp all_steps(ids, db), do: ids |> Enum.chunk_every(500) |> Enum.reduce(%{}, &Map.merge(steps(db, &1), &2))

  defp about([first | _] = group, steps) do
    last = List.last(group)
    all = Enum.flat_map(group, &Map.get(steps, &1.id, []))
    sum = fn key -> if Enum.any?(all, & &1[key]), do: Enum.sum_by(all, &(&1[key] || 0)) end

    %{
      id: first.session || first.ref,
      request: first.id,
      at: first.at,
      last_at: last.at,
      via: first.via,
      client: first.client,
      title: Enum.find_value(group, "", &(&1.text != "" && titled(&1.text))),
      asked: length(group),
      ms: Enum.sum_by(group, &(&1.ms || 0)),
      failed: Enum.count(group, &(&1.outcome in ["failed", "missed"])),
      calls: Enum.count(all, &Timeline.call?/1),
      tools: Enum.count(all, &(&1.kind == "tool")),
      agents: Enum.count(all, &(&1.kind == "agent")),
      tokens_in: sum.(:tokens_in),
      tokens_out: sum.(:tokens_out)
    }
  end

  # What `whittle retro` would look at: missed requests by the model the
  # Whittle would pick for them now (or one being built), failed ones by the model
  # that failed. `:suggest`, given a request, gives a model's name or nil.
  defp retro_of(rows, opts) do
    wrong = Enum.filter(rows, &(&1.outcome in ["missed", "failed"]))
    suggest = if Enum.any?(wrong, &(&1.outcome == "missed")), do: opts[:suggest] || suggester(), else: fn _ -> nil end

    wrong
    |> Enum.group_by(fn r -> if r.outcome == "failed", do: r.model || "none", else: suggested(suggest, r.text) end)
    |> Enum.map(fn {model, list} ->
      %{
        model: model,
        missed: Enum.count(list, &(&1.outcome == "missed")),
        failed: Enum.count(list, &(&1.outcome == "failed")),
        examples: list |> Enum.sort_by(&(-&1.id)) |> Enum.map(& &1.text) |> Enum.uniq() |> Enum.take(3)
      }
    end)
    |> Enum.sort_by(&{-(&1.missed + &1.failed), &1.model})
  end

  defp suggested(suggest, text) do
    suggest.(text) || "none"
  rescue
    _ -> "none"
  end

  # As Whittle would decide now (see `Whittle.Missed.suggester/1`).
  defp suggester do
    suggest = Whittle.Missed.suggester()

    fn text ->
      case suggest.(text) do
        {name, _} -> name
        _ -> nil
      end
    end
  rescue
    _ -> fn _ -> nil end
  end

  # Loaded now: those whose last event wasn't a stop, and that a Whittle of
  # yours still keeps (`:kept`, the ports, for tests). What happened lately, newest first.
  defp engines_of(db, opts) do
    events =
      for [at, event, model, kind, port, load_ms, reason] <-
            Store.all(
              db,
              "select at, event, model, kind, port, load_ms, reason from engines where at >= ? order by id desc",
              [since(opts)]
            ),
          do: %{at: at, event: event, model: model, kind: kind, port: port, load_ms: load_ms, reason: reason}

    kept = Keyword.get_lazy(opts, :kept, &kept/0)

    loaded =
      events
      |> Enum.uniq_by(&{&1.model, &1.port})
      |> Enum.filter(&(&1.event != "stop" and (kept == nil or &1.port in kept)))
      |> Enum.map(fn e -> Map.merge(Map.take(e, [:model, :kind, :port]), %{since: started(events, e)}) end)

    %{loaded: loaded, recent: Enum.take(events, opts[:limit] * 2)}
  end

  defp started(events, e) do
    case Enum.find(events, &(&1.event == "start" and &1.model == e.model and &1.port == e.port)) do
      nil -> e.at
      s -> s.at
    end
  end

  defp kept do
    for %{port: port} <- Whittle.Engine.kept(), do: port
  rescue
    _ -> nil
  end

  defp trainings_of(db, opts) do
    for [at, what, steps, minutes, peak_gb, scores, kept, error] <-
          Store.all(
            db,
            "select at, what, steps, minutes, peak_gb, scores, kept, error from trainings order by id desc limit ?",
            [opts[:limit]]
          ) do
      %{
        at: at,
        what: what,
        steps: steps,
        minutes: minutes,
        peak_gb: peak_gb,
        scores: scores && with({:ok, s} <- JSON.decode(scores), do: s, else: (_ -> nil)),
        kept: if(kept, do: kept == 1),
        error: error
      }
    end
  end

  @doc "How big the file is, and how many requests it has, for `whittle check`."
  def size(file \\ Stats.file()) do
    case File.stat(file) do
      {:ok, %{size: bytes}} ->
        [[n]] = Store.open(file, &Store.all(&1, "select count(*) from requests", []))
        %{bytes: bytes, requests: n}

      _ ->
        %{bytes: 0, requests: 0}
    end
  end
end
