defmodule Whittle.Jobs do
  @moduledoc """
  Things to do later, once or again and again: a reminder, or something Whittle
  looks up and tells you. macOS's own scheduler, launchd, starts each one, so
  nothing of Whittle's has to stay running. If the Mac is asleep then, it
  happens on waking.

  A job only ever shows a notification. It can't change anything.
  """
  alias Whittle.{Kit, Models}

  @launchctl "/bin/launchctl"
  @days ~w(sunday monday tuesday wednesday thursday friday saturday)
  @months ~w(jan feb mar apr may jun jul aug sep oct nov dec)
  @clock "(noon|midnight|\\d{1,2}(?::\\d\\d)?\\s?(?:[ap]m)?)"
  @units %{"minute" => 1, "min" => 1, "hour" => 60, "hr" => 60, "day" => 1440, "week" => 10_080}
  @most 30

  ## What's asked

  @doc "The job that's plainly meant, or nil."
  def hint(request) do
    cond do
      request =~ ~r/\A\W*(please\s+)?(cancel|stop|forget|remove|clear|delete)\b/i -> "cancel"
      request =~ ~r/\b(my|any|what|which|list|show)\b.*\b(reminders?|scheduled|schedules?|cron ?jobs?|alarms?)\b/i -> "list"
      request =~ ~r/\bremind\b|\breminder\b|\balarm\b|\b(ping|nudge|poke|buzz|alert) me\b/i -> "remind"
      match?({:ok, _, _}, at(request, NaiveDateTime.local_now())) -> "look"
      true -> nil
    end
  end

  @doc """
  When, as `{:ok, when, the rest of the request}`, or `{:error, why}`, or
  `{:unsure, why}` when the words only partly say it. `when` is kept as plain JSON.

  The words only settle it when every word about when was used: one left over,
  such as "the 20th" in "on the 20th at 9am", means they didn't understand it all.
  """
  def at(request, now) do
    Enum.find_value(
      [&cron/2, &again/2, &after_while/2, &once/2],
      {:error, "Say when, such as: in 20 minutes, tomorrow at 9, or every weekday at 9."},
      fn f -> f.(request, now) end
    )
  end

  # Only if nothing about when is left over. Otherwise it's for a model to read.
  defp settle(rest, settled) do
    if timeish?(rest),
      do: {:unsure, "Whittle couldn't tell when. Say when, such as: on 20 December at 9, in 20 minutes, or every weekday at 9."},
      else: settled.()
  end

  @doc "Whether some words say anything about when: a day, a date, a time of day, or how long or how often."
  def timeish?(text) do
    days = Enum.join(@days, "|")

    many =
      "\\d+|an?|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|fifteen|twenty|thirty|forty|fifty|few|couple(?: of)?|half an?|several"

    [
      ~r/\b(?:#{days})s?\b|\b(?:mon|tues?|weds?|thu|thur|thurs|fri)\b/i,
      ~r/\b(?:jan|feb|mar|apr|jun|jul|aug|sept?|oct|nov|dec|january|february|march|april|june|july|august|september|october|november|december)\b|\bmay\s+\d|\d(?:st|nd|rd|th)?\s+(?:of\s+)?may\b/i,
      ~r/\b\d{1,2}(?:st|nd|rd|th)\b|\bthe\s+(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|eleventh|twelfth|\w+teenth|twentieth|thirtieth|twenty[- ]?(?:first|second|third|\w+th)|thirty[- ]?first|last)\b/i,
      ~r/\b(?:today|tonight|tonite|tomorrow|tmrw|tmr|tmw|tomorow|tommorow|tommorrow|2moro|2morrow|yesterday|weekends?|weekdays?|fortnight)\b/i,
      ~r/\b(?:mornings?|afternoons?|evenings?|nights?|noon|midday|midnight|lunchtime|eod)\b/i,
      ~r/\b\d{1,2}(?:[:.]\d\d)?\s?(?:am|pm|a\.m\.|p\.m\.)(?!\w)|\b\d{1,2}:\d\d\b|\bo'?clock\b|\b(?:half|quarter)\s+(?:past|to)\b|\bhalf\s+\d|\b(?:at|by|until|till)\s+\d/i,
      ~r/\b(?:#{many})\s*(?:secs?|seconds?|mins?|minutes?|hrs?|hours?|days?|wks?|weeks?|months?|years?)\b|\b\d+\s*[mhdw]\b|\band a half\b/i,
      ~r/\b(?:next|this|last|coming|following)\s+(?:week|month|year|weekend)\b|\b(?:every|each|daily|nightly|weekly|biweekly|fortnightly|monthly|hourly|yearly|annually|later|soon|sometime|someday|ago|asap|last)\b|\bin\s+\d/i,
      ~r/\b\d{4}-\d\d-\d\d\b|\b\d{1,2}\/\d{1,2}(?:\/\d{2,4})?\b/
    ]
    |> Enum.any?(&Regex.match?(&1, text))
  end

  # "0 9 * * 1-5": only what launchd can do without thousands of entries.
  defp cron(request, _) do
    field = "(?:\\*(?:/\\d{1,2})?|\\d{1,2}(?:-\\d{1,2})?(?:,\\d{1,2}(?:-\\d{1,2})?)*)"

    with [said | fields] <-
           Regex.run(Regex.compile!("(?<!\\S)" <> Enum.map_join(1..5, "\\s+", fn _ -> "(#{field})" end) <> "(?!\\S)"), request) do
      lists =
        for {f, {name, from, to}} <-
              Enum.zip(fields, [{"Minute", 0, 59}, {"Hour", 0, 23}, {"Day", 1, 31}, {"Month", 1, 12}, {"Weekday", 0, 7}]),
            do: {name, values(f, from, to)}

      cond do
        Enum.any?(lists, fn {_, v} -> v == :bad end) ->
          {:error, "That isn't a time cron understands."}

        Enum.product(for {_, v} <- lists, v != :any, do: length(v)) > 200 ->
          {:error, "That's more often than Whittle does things. Every 5 minutes is the most."}

        # Cron means either day, and launchd means both.
        match?([_, _, {_, [_ | _]}, _, {_, [_ | _]}], lists) ->
          {:error, "Say a day of the month or a day of the week, not both."}

        hd(lists) == {"Minute", :any} ->
          {:error, "That's more often than Whittle does things. Every 5 minutes is the most."}

        true ->
          rest = cut(request, said)
          settle(rest, fn -> {:ok, %{"each" => combine(lists), "says" => "cron #{said}"}, rest} end)
      end
    end
  end

  defp values("*", _, _), do: :any
  defp values("*/" <> n, from, to), do: if((n = String.to_integer(n)) > 0, do: Enum.to_list(from..to//n), else: :bad)

  defp values(text, from, to) do
    list =
      Enum.flat_map(String.split(text, ","), fn part ->
        case part |> String.split("-") |> Enum.map(&String.to_integer/1) do
          [a] -> [a]
          [a, b] when a <= b -> Enum.to_list(a..b)
          _ -> [-1]
        end
      end)

    if Enum.all?(list, &(&1 in from..to)), do: list, else: :bad
  end

  defp combine(lists) do
    for {name, v} <- lists, v != :any, reduce: [%{}] do
      made -> for m <- made, x <- v, do: Map.put(m, name, x)
    end
  end

  defp again(request, _) do
    names = Enum.join(@days, "|")

    cond do
      m = Regex.run(~r/\bevery\s+(\d+)?\s*(minute|min|hour)s?\b/i, request) ->
        minutes = if(Enum.at(m, 1) == "", do: 1, else: String.to_integer(Enum.at(m, 1))) * @units[String.downcase(Enum.at(m, 2))]

        rest = cut(request, hd(m))

        settle(rest, fn ->
          if minutes in 5..1440,
            do: {:ok, %{"seconds" => minutes * 60, "says" => "every #{long(minutes)}"}, rest},
            else: {:error, "From every 5 minutes to every day."}
        end)

      m =
          Regex.run(
            ~r/\b(?:every|each)\s+(?:(morning)|(evening|night)|(day)|(weekday|work(?:ing)? ?day)|(weekend)|((?:#{names})s?(?:(?:,| and|, and) (?:#{names})s?)*))\b|\b(daily)\b/i,
            request
          ) ->
        {h, min, said} = clock(request, if(hd(m) =~ ~r/evening|night/i, do: {18, 0}, else: {9, 0}))
        what = String.downcase(hd(m))

        days =
          cond do
            what =~ ~r/weekday|work/ -> Enum.to_list(1..5)
            what =~ "weekend" -> [0, 6]
            what =~ ~r/day, |day and|#{names}/ -> for {d, i} <- Enum.with_index(@days), what =~ d, do: i
            true -> []
          end

        each =
          if days == [],
            do: [%{"Hour" => h, "Minute" => min}],
            else: for(d <- days, do: %{"Hour" => h, "Minute" => min, "Weekday" => d})

        rest = request |> cut(said) |> cut(hd(m))
        settle(rest, fn -> {:ok, %{"each" => each, "says" => "#{what} at #{h}:#{pad(min)}"}, rest} end)

      true ->
        nil
    end
  end

  defp after_while(request, now) do
    case Regex.run(~r/\bin\s+(an?|half an|\d+)\s*(min|minute|hour|hr|day|week)s?(\s+and\s+a\s+half)?\b/i, request) do
      [said, n, unit | half] ->
        one = @units[String.downcase(unit)]

        minutes =
          case String.downcase(n) do
            "half an" -> div(one, 2)
            a when a in ["a", "an"] -> one
            n -> String.to_integer(n) * one
          end

        minutes = if half in [[], [""]], do: minutes, else: minutes + div(one, 2)

        # launchd works in whole minutes, so it's never early.
        later = NaiveDateTime.add(now, minutes * 60 + 59)
        rest = cut(request, said)
        settle(rest, fn -> if minutes > 0, do: single(later, now, rest), else: {:error, "That's now."} end)

      nil ->
        nil
    end
  end

  defp once(request, now) do
    today = NaiveDateTime.to_date(now)

    day =
      Regex.run(
        ~r/\b(?:on\s+|next\s+|this\s+)?(today|tonight|tonite|tomorrow|tmrw|tmr|tomorow|tommorow|tommorrow|2moro|2morrow|#{Enum.join(@days, "|")})\b/i,
        request
      )

    # In the morning or evening of that day.
    part = Regex.run(~r/\b(?:in\s+the\s+|this\s+)?(morning|evening|night)\b/i, request)

    dated =
      Regex.run(
        ~r/\b(?:on\s+)?(?:the\s+)?(?:(20\d\d)-(\d\d)-(\d\d)|(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?(#{Enum.join(@months, "|")})\w*)\b/i,
        request
      )

    {h, m, said} = clock(request, nil) || {nil, nil, nil}

    date =
      cond do
        dated -> date(dated, today)
        day -> named(day_name(Enum.at(day, 1)), today)
        true -> today
      end

    # When it isn't said: tonight at 8 pm, an evening at 6 pm, or else 9 am.
    late = if(day && day_name(Enum.at(day, 1)) == "tonight", do: "night", else: part && String.downcase(Enum.at(part, 1)))
    default = %{"night" => 20, "evening" => 18}[late] || 9

    cond do
      day == nil and dated == nil and h == nil and part == nil ->
        nil

      date == nil ->
        {:error, "That isn't a date."}

      true ->
        rest = request |> cut(said) |> cut(day && hd(day)) |> cut(dated && hd(dated)) |> cut(part && hd(part))

        settle(rest, fn ->
          {h, m} = {h || default, m || 0}
          # "Tonight at 8" is in the evening.
          h = if late in ["night", "evening"] and h < 12, do: h + 12, else: h
          at = NaiveDateTime.new!(date, Time.new!(h, m, 0))

          at =
            if NaiveDateTime.compare(at, now) == :lt and day == nil and dated == nil and
                 not (part != nil and hd(part) =~ ~r/this/i), do: NaiveDateTime.add(at, 86_400), else: at

          single(at, now, rest)
        end)
    end
  end

  defp day_name(said) do
    case String.downcase(said) do
      "tonite" -> "tonight"
      t when t in ~w(tmrw tmr tomorow tommorow tommorrow 2moro 2morrow) -> "tomorrow"
      day -> day
    end
  end

  defp date([_, y, m, d], _) when y != "",
    do: Date.from_iso8601("#{y}-#{m}-#{d}") |> then(&if match?({:ok, _}, &1), do: elem(&1, 1))

  defp date([_, _, _, _, d, month], today) do
    month = Enum.find_index(@months, &(&1 == String.downcase(month))) + 1

    with {:ok, date} <- Date.new(today.year, month, String.to_integer(d)) do
      if Date.before?(date, today), do: %{date | year: today.year + 1}, else: date
    else
      _ -> nil
    end
  end

  defp named(day, today) when day in ["today", "tonight"], do: today
  defp named("tomorrow", today), do: Date.add(today, 1)

  defp named(day, today) do
    ahead = Integer.mod(Enum.find_index(@days, &(&1 == day)) - Integer.mod(Date.day_of_week(today), 7), 7)
    Date.add(today, if(ahead == 0, do: 7, else: ahead))
  end

  defp single(at, now, rest) do
    cond do
      NaiveDateTime.compare(at, now) != :gt ->
        {:error, "That time has passed."}

      NaiveDateTime.diff(at, now, :day) > 364 ->
        {:error, "That's more than a year away."}

      true ->
        {:ok, %{"once" => Calendar.strftime(at, "%Y-%m-%d %H:%M"), "says" => Calendar.strftime(at, "%a %-d %b at %H:%M")}, rest}
    end
  end

  # A time of day. A number alone must follow "at".
  defp clock(request, default) do
    case Regex.run(Regex.compile!("\\bat\\s+#{@clock}(?![\\w:])", "i"), request) ||
           Regex.run(~r/\b(noon|midnight|\d{1,2}:\d\d|\d{1,2}(?::\d\d)?\s?[ap]m)\b/i, request) do
      [said, text] -> with {h, m} <- hour(String.downcase(text)), do: {h, m, said}, else: (_ -> default && add(default))
      nil -> default && add(default)
    end
  end

  defp add({h, m}), do: {h, m, nil}
  defp hour("noon"), do: {12, 0}
  defp hour("midnight"), do: {0, 0}

  defp hour(text) do
    [_, h, m, half] = Regex.run(~r/\A(\d+)(?::(\d+))?\s?([ap]m)?\z/, text) |> Kernel.++(["", "", ""]) |> Enum.take(4)
    {h, m} = {String.to_integer(h), if(m == "", do: 0, else: String.to_integer(m))}
    h = if half != "", do: rem(h, 12) + if(half == "pm", do: 12, else: 0), else: h
    if h in 0..23 and m in 0..59, do: {h, m}
  end

  defp long(m) when rem(m, 60) == 0, do: if(m == 60, do: "hour", else: "#{div(m, 60)} hours")
  defp long(m), do: "#{m} minutes"
  defp pad(n), do: n |> to_string() |> String.pad_leading(2, "0")
  defp cut(text, nil), do: text
  defp cut(text, said), do: String.replace(text, said, " ", global: false)

  ## Doing it

  def plan(command, request, target, _run, now \\ NaiveDateTime.local_now())

  def plan("list", _, _, _, _), do: {:ok, %{}}

  def plan("cancel", request, target, _, _) do
    said =
      ~r/\w+/
      |> Regex.scan(String.downcase(request))
      |> List.flatten()
      |> Enum.reject(&(&1 in ~w(cancel stop forget remove clear the my a an reminder reminders job to about me all of)))

    jobs = Enum.map(all(), &{&1, label(&1)})

    found =
      cond do
        target ->
          for {j, l} <- jobs, l == target, do: {j, l}

        match?([_], jobs) ->
          jobs

        true ->
          for {j, l} <- jobs,
              words = String.downcase(l) |> String.split(~r/\W+/),
              said != [] and Enum.any?(said, &(&1 in words)),
              do: {j, l}
      end

    case found do
      [{job, label}] -> {:ask, %{"id" => job["id"]}, "Cancel: #{label}"}
      _ when jobs == [] -> {:error, "Nothing is scheduled."}
      [] -> {:choose, Enum.map(jobs, &elem(&1, 1))}
      some -> {:choose, Enum.map(some, &elem(&1, 1))}
    end
  end

  def plan(command, request, _, run, now) do
    case at(request, now) do
      {:ok, at, rest} -> with {:ok, what} <- what(command, rest, run), do: job(command, at, what, now)
      # Nothing it knows says when, or not all of it, which a model may read: see `planned/5`.
      {:unsure, why} -> {:unsure, why}
      {:error, "Say when" <> _ = why} -> {:unsure, why}
      error -> error
    end
  end

  defp job(command, at, what, now) do
    if length(all()) >= @most do
      {:error, "That's #{@most} already. Cancel one first."}
    else
      job = %{"kind" => command, "what" => what, "when" => at}
      does = if command == "remind", do: "Remind you: #{what}", else: "Look up and tell you: #{what}"
      often = if at["once"], do: "Once", else: "Again and again"

      next =
        if at["once"],
          do: "",
          else: "\nNext: #{Enum.map_join(next(at, now, 3), ", ", &Calendar.strftime(&1, "%a %-d %b %H:%M"))}."

      {:ask, job, "#{does}\n#{often}, #{at["says"]}.#{next}"}
    end
  end

  ## What a model read

  @doc """
  What the model's given to read: the request as it is. It only says the
  pieces, and Whittle works out the date, so it isn't told when it is now.
  """
  def reading(request, _now \\ nil), do: request

  @doc """
  The plan for what a model read a request as. A small model can't be trusted
  to add up dates, so it only says the pieces, and Whittle works out when:

      {"in": {"hours": 1, "minutes": 30}, "text": "..."}      once, after a while (days, hours, minutes)
      {"on": "monday", "time": "09:00", "text": "..."}         once, today, tomorrow, or the next monday
      {"day": 20, "month": 12, "time": "09:00", "text": "..."} once, on a date (the next 20th, without month)
      {"time": "15:30", "text": "..."}                         once, the next 15:30
      {"every": "weekday", "time": "09:00", "text": "..."}     again: day, weekday, weekend, a day's name or a list
      {"every": "month", "day": 1, "time": "09:00", ...}       again, on a day of each month
      {"every": {"minutes": 15}, "text": "..."}                again, every so often (minutes or hours)

  A time is "HH:MM", 09:00 if it isn't said. Each is checked as strictly as the
  words are: only these keys, the time ahead and within a year, as often as
  launchd can keep to, and every word of the text said in the request.
  Anything else is turned down with `{:error, why}`.
  """
  def planned(command, said, request, run, now \\ NaiveDateTime.local_now())

  def planned(command, %{"text" => text} = said, request, run, now) when command in ["remind", "look"] and is_binary(text) do
    with :ok <-
           if(Map.keys(said) -- ~w(in on day month time every text) == [], do: :ok, else: {:error, "Whittle couldn't tell when."}),
         :ok <- if(Whittle.Reads.grounded?(text, request), do: :ok, else: {:error, "Whittle couldn't tell what to say."}),
         :ok <- if(timeish?(text), do: {:error, "Whittle couldn't tell what to say."}, else: :ok),
         :ok <- covered(said, request),
         {:ok, at} <- read_when(Map.delete(said, "text"), now),
         {:ok, what} <- what(command, text, run) do
      job(command, at, what, now)
    end
  end

  def planned(_, _, _, _, _),
    do: {:error, "Whittle couldn't tell when. Say when, such as: in 20 minutes, tomorrow at 9, or every weekday at 9."}

  # Each kind of thing the request says about when has a piece the model said, and
  # each piece was said in the request, so it can't leave out "the 20th" or make
  # a reminder repeat that was only once.
  defp covered(said, request) do
    days = Enum.join(@days, "|")
    every = is_map_key(said, "every")
    later = is_map(said["in"]) or is_map(said["every"])

    says = fn pattern -> Regex.match?(pattern, request) end

    checks = [
      {says.(
         ~r/\d(?:[:.]\d\d)?\s?(?:am|pm)\b|\b\d{1,2}:\d\d\b|\b(?:at|by)\s+\d|\b(?:noon|midday|midnight|afternoon|evening|tonight|tonite|night)\b|o'?clock|\b(?:half|quarter)\s+(?:past|to)\b|\bhalf\s+\d/i
       ), is_map_key(said, "time") or later},
      {says.(
         ~r/\b\d{1,2}(?:st|nd|rd|th)\b|\b(?:jan|feb|mar|apr|jun|jul|aug|sept?|oct|nov|dec)[a-z]*\.?\s+\d|\d(?:st|nd|rd|th)?\s+(?:of\s+)?(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)/i
       ), is_map_key(said, "day")},
      {says.(~r/\b(?:#{days})\b/i), is_map_key(said, "on") or every},
      {says.(~r/\b(?:today|tonight|tonite|tomorrow|tmrw|tmr|tomorow|tommorow|tommorrow|2moro|2morrow)\b/i),
       is_map_key(said, "on")},
      {says.(~r/\bin\s+(?:an?|half|\d+|one|two|three|four|five|six|seven|eight|nine|ten|few|couple)\b/i),
       is_map_key(said, "in") or every},
      {says.(
         ~r/\b(?:every|each|daily|nightly|weekly|monthly|hourly)\b|\b(?:weekends|weekdays|mornings|evenings|nights|(?:#{days})s)\b/i
       ), every},
      # And the other way round.
      {every,
       says.(
         ~r/\b(?:every|each|daily|nightly|weekly|monthly|hourly)\b|\b(?:weekends?|weekdays?|mornings|evenings|nights|(?:#{days})s)\b/i
       )},
      {is_map_key(said, "in"), says.(~r/\bin\b/i)},
      {is_map_key(said, "month"), says.(~r/\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)/i)},
      {is_map_key(said, "day"), says.(~r/\d|\b(?:first|second|third|\w+th|twenty|thirty|last)\b/i)},
      {is_binary(said["on"]) and said["on"] in @days,
       is_binary(said["on"]) and says.(~r/\b#{String.slice(to_string(said["on"]), 0, 3)}/i)},
      {said["on"] == "tomorrow", says.(~r/\b(?:tomorrow|tmrw|tmr|tomorow|tommorow|tommorrow|2moro|2morrow)\b/i)},
      {said["on"] == "today", says.(~r/\b(?:today|tonight|tonite|this|later)\b/i)}
    ]

    if Enum.all?(checks, fn {said?, has?} -> not said? or has? end),
      do: :ok,
      else: {:error, "Whittle couldn't tell when. Say when, such as: on 20 December at 9, in 20 minutes, or every weekday at 9."}
  end

  @often %{"minutes" => 1, "hours" => 60}

  # Every so often.
  defp read_when(%{"every" => %{} = every} = said, _) when map_size(said) == 1 do
    case Map.to_list(every) do
      [{unit, n}] when is_map_key(@often, unit) and is_integer(n) and n > 0 ->
        minutes = n * @often[unit]

        if minutes in 5..1440,
          do: {:ok, %{"seconds" => minutes * 60, "says" => "every #{long(minutes)}"}},
          else: {:error, "From every 5 minutes to every day."}

      _ ->
        {:error, "Whittle couldn't tell when."}
    end
  end

  # A day of each month.
  defp read_when(%{"every" => "month", "day" => day} = said, _) when is_integer(day) and day in 1..31 do
    with :ok <- only(said, ~w(every day time)), {:ok, h, m} <- time_of(said) do
      {:ok, %{"each" => [%{"Day" => day, "Hour" => h, "Minute" => m}], "says" => "on day #{day} of each month at #{h}:#{pad(m)}"}}
    end
  end

  # Days of the week, or every day.
  defp read_when(%{"every" => every} = said, _) when is_binary(every) or is_list(every) do
    with :ok <- only(said, ~w(every time)), {:ok, days} <- weekdays(every), {:ok, h, m} <- time_of(said) do
      each =
        if days == [],
          do: [%{"Hour" => h, "Minute" => m}],
          else: for(d <- days, do: %{"Hour" => h, "Minute" => m, "Weekday" => d})

      {:ok, %{"each" => each, "says" => "#{said_days(every)} at #{h}:#{pad(m)}"}}
    end
  end

  # After a while. launchd works in whole minutes, so it's never early.
  defp read_when(%{"in" => %{} = later} = said, now) when map_size(said) == 1 do
    units = %{"days" => 1440, "hours" => 60, "minutes" => 1}

    if later != %{} and Enum.all?(later, fn {k, v} -> is_map_key(units, k) and is_integer(v) and v >= 0 end) do
      minutes = Enum.sum(for {k, v} <- later, do: v * units[k])
      if minutes > 0, do: once_at(NaiveDateTime.add(now, minutes * 60 + 59), now), else: {:error, "That's now."}
    else
      {:error, "Whittle couldn't tell when."}
    end
  end

  # Once, on a day.
  defp read_when(said, now) when not is_map_key(said, "every") and not is_map_key(said, "in") do
    today = NaiveDateTime.to_date(now)

    with :ok <- only(said, ~w(on day month time)),
         {:ok, h, m} <- time_of(said),
         {:ok, date} <- day_of(said, today) do
      at = NaiveDateTime.new!(date || today, Time.new!(h, m, 0))
      # A time alone is the next one.
      at = if date == nil and NaiveDateTime.compare(at, now) != :gt, do: NaiveDateTime.add(at, 86_400), else: at
      once_at(at, now)
    end
  end

  defp read_when(_, _), do: {:error, "Whittle couldn't tell when."}

  defp once_at(at, now) do
    case single(at, now, "") do
      {:ok, at, _} -> {:ok, at}
      error -> error
    end
  end

  defp only(said, keys), do: if(Map.keys(said) -- keys == [], do: :ok, else: {:error, "Whittle couldn't tell when."})

  defp time_of(%{"time" => time}) when is_binary(time) do
    case Regex.run(~r/\A([01]\d|2[0-3]):([0-5]\d)\z/, time) do
      [_, h, m] -> {:ok, String.to_integer(h), String.to_integer(m)}
      _ -> {:error, "That isn't a time."}
    end
  end

  defp time_of(said) when not is_map_key(said, "time"), do: {:ok, 9, 0}
  defp time_of(_), do: {:error, "That isn't a time."}

  # nil is today, or tomorrow once the time's passed.
  defp day_of(%{"on" => on} = said, today) when is_binary(on) and not is_map_key(said, "day") and not is_map_key(said, "month") do
    if on in ["today", "tomorrow" | @days], do: {:ok, named(on, today)}, else: {:error, "That isn't a day."}
  end

  defp day_of(%{"day" => day} = said, today) when is_integer(day) and not is_map_key(said, "on") do
    case said["month"] do
      nil ->
        # The next one: this month's, or next month's.
        this = Date.new(today.year, today.month, day)
        next = Date.new(today.year + div(today.month, 12), rem(today.month, 12) + 1, day)

        case {this, next} do
          {{:ok, d}, _} when d.day >= today.day -> {:ok, d}
          {_, {:ok, d}} -> {:ok, d}
          _ -> {:error, "That isn't a date."}
        end

      month when is_integer(month) and month in 1..12 ->
        case Date.new(today.year, month, day) do
          {:ok, d} -> {:ok, if(Date.before?(d, today), do: %{d | year: today.year + 1}, else: d)}
          _ -> {:error, "That isn't a date."}
        end

      _ ->
        {:error, "That isn't a date."}
    end
  end

  defp day_of(said, _) when not is_map_key(said, "on") and not is_map_key(said, "day") and not is_map_key(said, "month"),
    do: {:ok, nil}

  defp day_of(_, _), do: {:error, "That isn't a date."}

  # [] is every day.
  defp weekdays(every) do
    named = Enum.with_index(@days)

    case every do
      "day" ->
        {:ok, []}

      "weekday" ->
        {:ok, Enum.to_list(1..5)}

      "weekend" ->
        {:ok, [0, 6]}

      day when day in @days ->
        {:ok, [Enum.find_index(@days, &(&1 == day))]}

      [_ | _] = list ->
        if Enum.all?(list, &(&1 in @days)), do: {:ok, for({d, i} <- named, d in list, do: i)}, else: {:error, "That isn't a day."}

      _ ->
        {:error, "That isn't a day."}
    end
  end

  defp said_days(list) when is_list(list), do: "every " <> Enum.join(list, " and ")
  defp said_days(day), do: "every " <> day

  @doc "The next `count` times a job's `when` comes, from `now`."
  def next(at, now, count \\ 3)
  def next(%{"once" => once}, _, _), do: [NaiveDateTime.from_iso8601!(once <> ":00")]
  def next(%{"seconds" => n}, now, count), do: for(i <- 1..count, do: NaiveDateTime.add(now, i * n))

  def next(%{"each" => list}, now, count) do
    today = NaiveDateTime.to_date(now)

    Enum.reduce_while(0..400, [], fn d, found ->
      date = Date.add(today, d)

      times =
        for e <- list,
            e["Month"] in [nil, date.month],
            e["Day"] in [nil, date.day],
            e["Weekday"] == nil or rem(e["Weekday"], 7) == rem(Date.day_of_week(date), 7),
            h <- if(e["Hour"], do: [e["Hour"]], else: 0..23),
            m <- if(e["Minute"], do: [e["Minute"]], else: 0..59),
            at = NaiveDateTime.new!(date, Time.new!(h, m, 0)),
            NaiveDateTime.compare(at, now) == :gt,
            do: at

      found = found ++ Enum.sort(times, NaiveDateTime)
      if length(found) >= count, do: {:halt, Enum.take(Enum.uniq(found), count)}, else: {:cont, found}
    end)
  end

  # The asking, wherever it's said, isn't what to be reminded of: nor are the
  # little words left next to it once when was taken out.
  defp what("remind", rest, _) do
    text =
      rest
      |> String.replace(
        ~r/(?:\b(?:please|pls|can you|could you|would you)\s+)?\b(?:remind me|ping me|nudge me|poke me|buzz me|alert me|set (?:a|an) (?:reminder|alarm)|reminder|alarm)\b/i,
        " ",
        global: false
      )
      |> tidy()
      |> String.replace(~r/\A(?:(?:to|that|about|for|of|and|then)\b[\s,]*)+/i, "")
      |> String.replace(~r/(?:[\s,]+(?:please|pls|thanks|on|at|and))+\z/i, "")
      |> tidy()

    {:ok, if(text == "", do: "Time's up", else: text |> String.slice(0, 200))}
  end

  # It must be something that can be looked up, so that's checked now and not at 3 am.
  defp what("look", rest, run) do
    text =
      rest
      |> String.replace(
        ~r/\A\W*(please\s+|can you\s+)?(tell me|show me|notify me( of| about)?|check|let me know|look up|run|schedule)\b/i,
        ""
      )
      |> tidy()

    case Kit.claim(text) do
      nil ->
        {:error, "Whittle has nothing that looks that up: #{text}"}

      name ->
        if name == Whittle.Capabilities.name("jobs"), do: {:error, "Say what to look up."}, else: looked(name, text, run)
    end
  end

  defp looked(name, text, run) do
    case Kit.plan(text, model: name, look: true, run: run) do
      {:ok, _} -> {:ok, text}
      {:choose, _, _} -> {:error, "That could be one of several. Say which."}
      {:ask, _} -> {:error, "A scheduled job only looks. It can't change things."}
      {_, why} -> {:error, why}
    end
  end

  defp tidy(text),
    do:
      text
      |> String.replace(~r/\s+/, " ")
      |> String.trim()
      |> String.replace(~r/[\p{Cc}\p{Cf}]/u, "")
      |> String.replace(~r/\A[,:]\s*|\s*[,:]\z/, "")

  def go("list", _, _) do
    case all() do
      [] -> {:ok, "Nothing is scheduled."}
      jobs -> {:ok, Enum.map_join(jobs, "\n", &"#{&1["what"]}\t#{&1["when"]["says"]}")}
    end
  end

  def go("cancel", %{"id" => id}, run) do
    drop(id, run)
    {:ok, "Cancelled."}
  end

  def go(_, job, run) do
    job = Map.put(job, "id", id())
    File.mkdir_p!(agents())
    File.write!(plist(job["id"]), property_list(job))

    case run.(@launchctl, ["bootstrap", domain(run), plist(job["id"])]) do
      {_, 0} ->
        save(all() ++ [job])
        {:ok, "Set for #{job["when"]["says"]}."}

      {out, _} ->
        File.rm(plist(job["id"]))
        {:error, "The Mac wouldn't schedule that: #{out |> String.trim() |> String.slice(0, 200)}"}
    end
  end

  ## When it's time

  @doc "Does a job, when launchd says it's time."
  def run(id, run \\ &command/2) do
    case Enum.find(all(), &(&1["id"] == id)) do
      nil ->
        {:error, "There's no job called that."}

      job ->
        tell(job, run)
        # Stopping the job stops this too, so it's the last thing.
        if job["when"]["once"], do: drop(id, run)
        {:ok, ""}
    end
  end

  defp tell(%{"kind" => "remind", "what" => what}, run), do: notify("Reminder", what, run)

  defp tell(%{"what" => what}, run) do
    said =
      with name when name != nil <- Kit.claim(what),
           {:ok, plan} <- Kit.plan(what, model: name, look: true),
           {:ok, out} <- Kit.go(plan) do
        Whittle.Screen.text(plan.command, out)
      else
        {:error, why} -> why
        _ -> "Whittle couldn't look that up."
      end

    notify(what, said, run)
  end

  # The words go in as arguments, so none of them can be run.
  defp notify(title, text, run) do
    script =
      "on run argv\ndisplay notification (item 2 of argv) with title \"Whittle\" subtitle (item 1 of argv) sound name \"Glass\"\nend run"

    run.("/usr/bin/osascript", ["-e", script, String.slice(title, 0, 80), String.slice(text, 0, 220)])
  end

  ## Keeping

  def all, do: Models.read_json(file(), [])

  defp drop(id, run) do
    save(Enum.reject(all(), &(&1["id"] == id)))
    File.rm(plist(id))
    run.(@launchctl, ["bootout", "#{domain(run)}/#{name(id)}"])
  end

  defp save(jobs), do: Models.write_json(file(), jobs)

  defp label(job), do: "#{job["what"]} (#{job["when"]["says"]})"
  defp id, do: :crypto.strong_rand_bytes(4) |> Base.encode16(case: :lower)
  defp name(id), do: "whittle.job.#{id}"
  defp domain(run), do: "gui/#{run.("/usr/bin/id", ["-u"]) |> elem(0) |> String.trim()}"
  defp agents, do: System.get_env("WHITTLE_AGENTS") || Path.expand("~/Library/LaunchAgents")
  defp plist(id), do: Path.join(agents(), name(id) <> ".plist")
  defp file, do: Path.join(Models.home(), "jobs.json")

  # What launchd is told.
  defp property_list(%{"id" => id, "when" => at}) do
    start =
      case at do
        %{"seconds" => n} ->
          "<key>StartInterval</key><integer>#{n}</integer>"

        %{"each" => list} ->
          "<key>StartCalendarInterval</key><array>#{Enum.map_join(list, &dict/1)}</array>"

        %{"once" => <<_year::binary-5, m::binary-2, "-", d::binary-2, " ", h::binary-2, ":", min::binary-2>>} ->
          "<key>StartCalendarInterval</key>" <>
            dict(Map.new([{"Month", m}, {"Day", d}, {"Hour", h}, {"Minute", min}], fn {k, v} -> {k, String.to_integer(v)} end))
      end

    text = fn list -> Enum.map_join(list, &"<string>#{escape(&1)}</string>") end
    home = Path.expand("~")

    """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
    <key>Label</key><string>#{name(id)}</string>
    <key>ProgramArguments</key><array>#{text.(["#{home}/.local/bin/whittle", "job", "run", id])}</array>
    <key>EnvironmentVariables</key><dict><key>PATH</key><string>#{escape("#{home}/.local/bin:#{home}/.local/share/mise/shims:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")}</string><key>PWD</key><string>#{escape(Models.home())}</string></dict>
    <key>WorkingDirectory</key><string>#{escape(Models.home())}</string>
    #{start}
    </dict></plist>
    """
  end

  defp dict(map), do: "<dict>" <> Enum.map_join(map, fn {k, v} -> "<key>#{k}</key><integer>#{v}</integer>" end) <> "</dict>"
  defp escape(text), do: text |> String.replace("&", "&amp;") |> String.replace("<", "&lt;") |> String.replace(">", "&gt;")

  defp command(program, args) do
    System.cmd(program, args, stderr_to_stdout: true)
  rescue
    _ -> {"", 1}
  end
end
