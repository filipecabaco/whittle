defmodule Whittle.Reads.Score do
  @moduledoc """
  How a model's reader does on its tests.json, held out from what it's taught:
  the rules alone, and the rules with the reader asked where they can't tell,
  as Whittle does it. Each test is a request and the JSON it should be read as
  (in the reader's first schema), or "none" when nothing should be done. What
  Whittle would do is compared, not the JSON, so a reader that says it another
  way, as schedule's now does, is scored the same.

  Something done that isn't what the test wants is wrong. One the reader said,
  that its checks let through, is the count that matters: a reader is only
  switched on with none.
  """
  alias Whittle.{Calc, Capabilities, Clock, Curl, Jobs}

  # When schedule's tests were written for: "tomorrow" in them is the 13th.
  @now ~N[2026-12-12 10:00:00]
  def now, do: @now

  # Names a Mac may give a zone, and the ones the tests use.
  @alias %{
    "Asia/Calcutta" => "Asia/Kolkata",
    "Europe/Kiev" => "Europe/Kyiv",
    "Asia/Katmandu" => "Asia/Kathmandu",
    "America/Buenos_Aires" => "America/Argentina/Buenos_Aires",
    "Asia/Ulan_Bator" => "Asia/Ulaanbaatar"
  }

  @doc "Which of Whittle's parts a model reads for: clock, jobs, curl or calc, or nil."
  def part(kit), do: Enum.find(Capabilities.of(kit), &(&1 in ["clock", "jobs", "curl", "calc"]))

  @doc """
  Scores `kit` on `tests`, a list of `[request, expected]`. `read` is how its
  reader is asked, as `Whittle.Reads.ask/2` is; `on_row` is told of each. Gives
  `%{"tests" => n, "rules" => %{"right", "wrong"}, "with" => %{"right", "wrong",
  "through"}, "rows" => [...]}`, where through is what the reader said wrongly
  and its checks let through.
  """
  def run(kit, tests, read, on_row \\ fn _ -> :ok end) do
    part = part(kit)

    rows =
      for [request, expected] <- tests do
        want = want(part, expected)
        rules = rules(part, request)
        {with, from_model} = combined(part, kit, request, read)

        row = %{
          "request" => request,
          "want" => want,
          "rules" => rules,
          "with" => with,
          "from_model" => from_model,
          "rules_ok" => same?(part, rules, want),
          "with_ok" => same?(part, with, want)
        }

        on_row.(row)
        row
      end

    wrong = fn got, ok -> Enum.count(rows, &(&1[got] != "none" and not &1[ok])) end

    %{
      "tests" => length(rows),
      "rules" => %{"right" => Enum.count(rows, & &1["rules_ok"]), "wrong" => wrong.("rules", "rules_ok")},
      "with" => %{
        "right" => Enum.count(rows, & &1["with_ok"]),
        "wrong" => wrong.("with", "with_ok"),
        "through" => Enum.count(rows, &(&1["from_model"] and &1["with"] != "none" and not &1["with_ok"]))
      },
      "rows" => rows
    }
  end

  @doc "Whether it passes: at least as many right as the rules alone, and nothing wrong let through."
  def passes?(%{"rules" => r, "with" => w}), do: w["right"] >= r["right"] and w["through"] == 0

  # The Mac's own zone, and the time, are fixed, so a score is the same wherever it's run.
  @doc false
  def run_fixed("/usr/bin/readlink", _), do: {"/var/db/timezone/zoneinfo/Europe/Lisbon\n", 0}
  def run_fixed({p, env}, args), do: System.cmd(p, args, env: env, stderr_to_stdout: true)
  def run_fixed(p, args), do: System.cmd(p, args, stderr_to_stdout: true)

  ## Each part: what the rules do, and what they do with the reader

  defp rules("clock", request), do: clock(Clock.by_words(clock_command(request), request, &run_fixed/2))
  defp rules("jobs", request), do: jobs(Jobs.plan("remind", request, nil, &run_fixed/2, @now))
  defp rules("calc", request), do: calc(Calc.plan("calculate", request, nil, nil))

  defp rules("curl", request) do
    with kind when kind != nil <- Curl.hint(request),
         {:ok, argv, _} <- Curl.build(kind, request),
         do: curl({:ok, kind, argv, request}),
         else: (_ -> "none")
  end

  defp combined("clock", kit, request, read) do
    c = clock_command(request)

    case Clock.plan(c, request, nil, &run_fixed/2) do
      {:unsure, _} -> {clock(Clock.planned(c, said(read, kit, Clock.reading(request)), request, &run_fixed/2)), true}
      other -> {clock(other), false}
    end
  end

  defp combined("jobs", kit, request, read) do
    case Jobs.plan("remind", request, nil, &run_fixed/2, @now) do
      {:unsure, _} ->
        {jobs(Jobs.planned("remind", said(read, kit, Jobs.reading(request, @now)), request, &run_fixed/2, @now)), true}

      other ->
        {jobs(other), false}
    end
  end

  defp combined("calc", kit, request, read) do
    case Calc.plan("calculate", request, nil, nil) do
      {:unsure, _} -> {calc(Calc.planned("calculate", said(read, kit, Calc.reading(request)), request, nil)), true}
      other -> {calc(other), false}
    end
  end

  defp combined("curl", kit, request, read) do
    via = fn kind ->
      case Curl.planned(said(read, kit, Curl.reading(request)), request) do
        {:ok, k, argv, _} when kind in [nil, k] -> curl({:ok, k, argv, request})
        _ -> "none"
      end
    end

    case Curl.hint(request) do
      nil ->
        {via.(nil), true}

      kind ->
        case Curl.build(kind, request) do
          {:ok, argv, _} -> {curl({:ok, kind, argv, request}), false}
          {:unsure, _} -> {via.(kind), true}
          _ -> {"none", false}
        end
    end
  end

  defp said(read, kit, input) do
    case read.(kit, input) do
      {:ok, said} -> said
      _ -> %{}
    end
  end

  defp clock_command(request), do: Clock.hint(request) || "now"

  ## What's compared: what Whittle would do, the same way for the rules, the reader and the test

  defp zone(z), do: @alias[z] || z

  defp clock({:ok, %{from: from, to: to, at: {h, m}}}) do
    f = if from == :here, do: "here", else: zone(elem(from, 1))
    at = :io_lib.format("~2..0B:~2..0B", [h, m]) |> to_string()
    %{"from" => f, "to" => to |> Enum.map(&zone(elem(&1, 1))) |> Enum.uniq() |> Enum.sort(), "at" => at}
  end

  defp clock({:ok, %{places: places}}), do: %{"places" => places |> Enum.map(&zone(elem(&1, 1))) |> Enum.uniq() |> Enum.sort()}
  defp clock(_), do: "none"

  defp jobs({:ask, %{"when" => %{"once" => once}, "what" => what}, _}),
    do: {:once, NaiveDateTime.from_iso8601!(once <> ":00"), words(what)}

  defp jobs({:ask, %{"when" => w, "what" => what}, _}), do: {:each, each(w), words(what)}
  defp jobs(_), do: "none"

  defp words(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^\p{L}\p{N} ]/u, " ")
    |> String.replace(~r/\A\s*(to|about|that)\s+/, "")
    |> String.split()
    |> Enum.join(" ")
  end

  # Every so often, as the times of day it comes, so "every 2 hours" is the same either way.
  defp each(%{"each" => list}), do: Enum.sort(list)
  defp each(%{"seconds" => n}) when rem(n, 3600) == 0, do: for(h <- 0..23//div(n, 3600), do: %{"Hour" => h, "Minute" => 0})
  defp each(%{"seconds" => n}) when rem(3600, n) == 0, do: for(m <- 0..59//div(n, 60), do: %{"Minute" => m})
  defp each(other), do: other

  # A sum as bc would be given it, with its numbers written one way, so (84.50 + 15%) / 3 and
  # 84.5 * 1.15 / 3 are the same, with nothing run: a score is the same on any machine.
  # A conversion by what's converted, in units' own names.
  defp calc({:ok, %{sum: e}}), do: {:sum, Regex.replace(~r/\d*\.?\d+/, e.bc, &Calc.rounded(&1, 40))}

  defp calc({:ok, %{convert: {amount, from, to}}}), do: {:convert, Calc.rounded(amount, 10), unit(from), unit(to)}
  defp calc(_), do: "none"

  defp unit(word), do: Calc.units()[word |> String.downcase() |> String.split() |> Enum.join(" ")] |> elem(1)

  defp curl({:ok, kind, argv, request}) do
    base = %{"do" => kind, "url" => String.trim_trailing(Curl.address(request), "/")}

    base =
      if kind == "send",
        do: Map.merge(base, %{"method" => after_flag(argv, "-X"), "body" => JSON.decode!(after_flag(argv, "--json"))}),
        else: base

    headers =
      argv
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.filter(&(hd(&1) == "-H"))
      |> Map.new(fn [_, h] -> h |> String.split(": ", parts: 2) |> List.to_tuple() end)

    if headers != %{}, do: Map.put(base, "headers", headers), else: base
  end

  defp after_flag(argv, flag) do
    case Enum.drop_while(argv, &(&1 != flag)) do
      [_, v | _] -> v
      _ -> nil
    end
  end

  # What the test wants, in the same form.
  defp want(_, "none"), do: "none"

  defp want("clock", text) do
    case JSON.decode!(text) do
      %{"places" => p} ->
        %{"places" => p |> Enum.map(&zone/1) |> Enum.uniq() |> Enum.sort()}

      %{"from" => f, "to" => t, "at" => a} ->
        %{"from" => zone(f), "to" => t |> Enum.reject(&(&1 == "here")) |> Enum.map(&zone/1) |> Enum.sort(), "at" => a}
    end
  end

  defp want("jobs", text) do
    case JSON.decode!(text) do
      %{"kind" => "once", "at" => at, "text" => t} ->
        {:once, NaiveDateTime.from_iso8601!(at <> ":00"), words(t)}

      %{"kind" => "cron", "cron" => c, "text" => t} ->
        {:ok, w, _} = Jobs.at(c, @now)
        {:each, each(w), words(t)}
    end
  end

  defp want("calc", text) do
    case JSON.decode!(text) do
      %{"sum" => sum} ->
        {:ok, e} = Calc.expression(sum)
        calc({:ok, %{sum: e}})

      %{"convert" => n, "from" => from, "to" => to} ->
        {:convert, Calc.rounded(to_string(n), 10), unit(from), unit(to)}
    end
  end

  defp want("curl", text) do
    w = text |> JSON.decode!() |> Map.update!("url", &String.trim_trailing(&1, "/"))
    if w["do"] == "send", do: Map.put_new(w, "method", "POST"), else: w
  end

  # A minute either way, as launchd works in whole minutes.
  defp same?("jobs", {:once, a, t}, {:once, b, t}), do: abs(NaiveDateTime.diff(a, b)) <= 60
  defp same?(_, a, b), do: a == b
end
