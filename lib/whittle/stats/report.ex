defmodule Whittle.Stats.Report do
  @moduledoc "What `whittle stats` prints, from `Whittle.Stats.Query`, for someone to read."
  alias Whittle.Stats.Timeline

  @doc "The summary, in a few lines."
  def said(s) do
    head =
      "Whittle, the last #{plural(s.days, "day")}#{if s.model, do: ", #{s.model}", else: ""}: #{plural(s.total, "request")}" <>
        " (kept #{s.kept_days} days; #{if s.recording, do: "on", else: "off: whittle stats on to start again"})"

    if s.total == 0 and s.engines.recent == [] and s.trainings == [] do
      head <> "\n  Nothing yet. Each request Whittle answers, or hands on, is noted here."
    else
      [
        head,
        totals(s),
        models(s.models),
        stages(s.stages),
        hours(s.hours),
        retro(s.retro),
        engines(s.engines),
        trainings(s.trainings),
        recent(s.recent)
      ]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join("\n\n")
      |> Kernel.<>("\n\nTo say how one went: whittle good [ID] [note], or whittle bad [ID] [note]")
    end
  end

  @doc "The latest sessions, a line each."
  def sessions([]), do: "No sessions yet. Each chat, and each run of requests from one terminal, is one."

  def sessions(list) do
    lines =
      for s <- list do
        did =
          [
            if(s.times > 1, do: "asked #{s.times} times", else: plural(s.asked, "request")),
            s.calls > 0 && plural(s.calls, "model call"),
            s.tools > 0 && plural(s.tools, "tool")
          ] ++
            [s.agents > 0 && plural(s.agents, "agent"), s.failed > 0 && "#{s.failed} failed or missed"]

        who = Enum.join(Enum.reject([s.via, s.client], &is_nil/1), " ")
        said = if s.title == "", do: "", else: ~s(  "#{short(s.title, 50)}")

        "  ##{s.request}  #{ago(s.last_at)}  #{who}  #{Timeline.time(s.ms)}  #{did |> Enum.filter(& &1) |> Enum.join(", ")}#{said}"
      end

    Enum.join(["Sessions, the latest first" | lines] ++ ["", "To see where one's time went: whittle stats session NUMBER"], "\n")
  end

  @label 24
  @bar 40

  @doc "A session: each request, its steps drawn against its time, and what stands out."
  def session(s) do
    tokens =
      if s.tokens_in || s.tokens_out,
        do: ", #{Timeline.thousands(s.tokens_in || 0)} tokens in and #{Timeline.thousands(s.tokens_out || 0)} out",
        else: ""

    head =
      "Session ##{s.request}, #{Enum.join(Enum.reject([s.via, s.client], &is_nil/1), " ")}, #{ago(s.last_at)}: " <>
        "#{plural(s.asked, "request")}, #{Timeline.time(s.ms)}, #{plural(s.calls, "model call")}, #{plural(s.tools, "tool call")}#{tokens}"

    Enum.join([head | Enum.map(s.requests, &timeline/1)] ++ ["  " <> Timeline.key()], "\n\n")
  end

  defp timeline(r) do
    said = if r.text == "", do: "", else: ~s(  "#{short(r.text, 60)}")
    head = "##{r.id}  #{r.outcome}  #{Timeline.time(r.ms)}#{said}"

    rows =
      for row <- r.rows do
        label = String.duplicate("  ", row.depth) <> row.label
        bar = row |> Timeline.bar(r.ms, @bar) |> Enum.map_join(&elem(&1, 0))
        time = String.pad_leading(Timeline.time(row.ms), 8)

        String.trim_trailing(
          "  #{String.pad_trailing(String.slice(label, 0, @label - 1), @label)}#{bar} #{time}  #{Timeline.about(row)}"
        )
      end

    order =
      if r.placed or r.rows == [],
        do: [],
        else: ["  When each step started wasn't kept then, so they're drawn one after another."]

    rest = if r.rows != [] and r.rest_ms >= 1_000, do: ["  #{Timeline.time(r.rest_ms)} was in none of these steps."], else: []
    Enum.join([head | rows] ++ order ++ rest ++ Enum.map(r.hints, &"  → #{&1.says}"), "\n")
  end

  defp totals(%{total: 0}), do: nil

  defp totals(s) do
    o = s.outcomes
    share = if s.sizes.small_share, do: ", #{pct(s.sizes.small_share)} small", else: ""

    "  answered #{o["answered"]}, composed #{o["composed"]}, handed on #{o["handed"]}, missed #{o["missed"]}, failed #{o["failed"]}#{share}\n" <>
      "  #{time(s.median_ms)} median, #{time(s.p90_ms)} p90"
  end

  defp models([]), do: nil

  defp models(list) do
    rows =
      for m <- Enum.take(list, 12) do
        [
          m.model,
          "#{m.requests}",
          pct(m.success_rate),
          "#{m.handed + m.missed}",
          "#{m.failed}",
          time(m.median_ms),
          time(m.p90_ms),
          if(m.good + m.bad > 0, do: "#{m.good}/#{m.bad}", else: "")
        ]
      end

    table(["By model", "asked", "ok", "handed", "failed", "median", "p90", "good/bad"], rows)
  end

  defp stages([]), do: nil

  defp stages(list) do
    all = list |> Enum.map(& &1.ms) |> Enum.sum()
    rows = for s <- list, do: [s.stage, time(s.ms), pct(s.ms / max(all, 1)), "#{s.requests}", time(s.median_ms)]
    table(["Where time goes", "in all", "share", "requests", "median"], rows)
  end

  defp hours([]), do: nil

  defp hours(list),
    do: "Busiest hours: " <> Enum.map_join(Enum.take(list, 3), ", ", &"#{pad2(&1.hour)}:00 (#{&1.requests})")

  defp retro([]), do: nil

  defp retro(list) do
    lines =
      for g <- Enum.take(list, 6) do
        what = Enum.reject([g.missed > 0 && "#{g.missed} missed", g.failed > 0 && "#{g.failed} failed"], &(&1 == false))
        ~s(  #{String.pad_trailing(g.model, 14)}#{Enum.join(what, ", ")}, such as "#{short(hd(g.examples ++ [""]), 60)}")
      end

    Enum.join(["Missed or failed, by the model that might take them (whittle retro)" | lines], "\n")
  end

  defp engines(%{loaded: [], recent: []}), do: nil

  defp engines(e) do
    loaded =
      if e.loaded == [],
        do: "  none loaded now",
        else: "  loaded now: " <> Enum.map_join(e.loaded, ", ", &"#{&1.model} (#{&1.kind}, port #{&1.port})")

    recent =
      for x <- Enum.take(e.recent, 4) do
        load = if x.load_ms, do: ", #{time(x.load_ms)} to load", else: ""
        reason = if x.reason, do: ": #{short(x.reason, 50)}", else: ""
        "  #{ago(x.at)}  #{x.event} #{x.model}#{load}#{reason}"
      end

    Enum.join(["Model servers", loaded | recent], "\n")
  end

  defp trainings([]), do: nil

  defp trainings(list) do
    lines =
      for t <- Enum.take(list, 5) do
        parts =
          [
            t.steps && "#{t.steps} steps",
            t.minutes && "#{t.minutes} min",
            t.peak_gb && "#{t.peak_gb} GB",
            t.error && "stopped: #{short(t.error, 50)}",
            t.kept == true && "kept",
            t.kept == false && !t.error && "not kept"
          ]
          |> Enum.filter(& &1)

        "  #{date(t.at)}  #{t.what}: #{Enum.join(parts, ", ")}"
      end

    Enum.join(["Teaching" | lines], "\n")
  end

  defp recent([]), do: nil

  defp recent(list) do
    lines =
      for r <- list do
        checked = if r.verified, do: ", checked", else: ""
        said = if r.good + r.bad > 0, do: " [#{if r.good > 0, do: "good", else: "bad"}]", else: ""
        model = r.model || "-"

        steps =
          if r.steps == [],
            do: "",
            else: "\n      " <> Enum.map_join(r.steps, " → ", &step_said/1)

        ~s(  ##{r.id}  #{ago(r.at)}  #{r.via}  #{model}  #{r.outcome}#{checked}  #{time(r.ms)}#{said}  "#{short(r.text, 50)}") <>
          steps
      end

    Enum.join(["Recent" | lines], "\n")
  end

  @doc "One step of a request, with how long it took."
  def step_said(s) do
    what =
      case s.kind do
        "decide" -> "deciding"
        "think" -> "medium model thinking"
        "load" -> "#{s.model} loading"
        "large_wait" -> "#{s.model} to first words"
        "large_answer" -> "#{s.model} answering"
        "large" -> "#{s.model} answering"
        "tool" -> s.tool || "a tool"
        "you" -> "waiting for you"
        _ -> Enum.join(Enum.reject([s.model || s.kind, s.size, s.outcome], &is_nil/1), " ")
      end

    if is_integer(s.ms) and s.ms > 0, do: "#{what} #{time(s.ms)}", else: what
  end

  defp table(head, rows) do
    widths = for i <- 0..(length(head) - 1), do: Enum.max(Enum.map([head | rows], &String.length(Enum.at(&1, i))))

    Enum.map_join([head | rows], "\n", fn row ->
      [first | rest] = Enum.zip(row, widths)

      "  " <>
        String.pad_trailing(elem(first, 0), elem(first, 1) + 2) <>
        Enum.map_join(rest, "  ", fn {c, w} -> String.pad_leading(c, w) end)
    end)
  end

  defp pct(nil), do: "-"
  defp pct(r), do: "#{round(r * 100)}%"

  defp time(nil), do: "-"
  defp time(ms) when ms < 1000, do: "#{ms} ms"
  defp time(ms) when ms < 60_000, do: "#{Float.round(ms / 1000, 1)} s"
  defp time(ms), do: "#{Float.round(ms / 60_000, 1)} min"

  defp ago(at) do
    s = max(System.os_time(:second) - at, 0)

    cond do
      s < 60 -> "#{s}s ago"
      s < 3600 -> "#{div(s, 60)}m ago"
      s < 86_400 -> "#{div(s, 3600)}h ago"
      true -> "#{div(s, 86_400)}d ago"
    end
  end

  defp date(at), do: at |> DateTime.from_unix!() |> DateTime.to_date() |> Date.to_iso8601()

  defp pad2(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  defp short(text, most), do: text |> to_string() |> String.replace(~r/\s+/, " ") |> String.slice(0, most)

  defp plural(1, word), do: "1 #{word}"
  defp plural(n, word), do: "#{n} #{word}s"
end
