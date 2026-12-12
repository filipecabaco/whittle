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
  @units %{"minute" => 1, "min" => 1, "hour" => 60, "day" => 1440, "week" => 10_080}
  @most 30

  ## What's asked

  @doc "The job that's plainly meant, or nil."
  def hint(request) do
    cond do
      request =~ ~r/\A\W*(please\s+)?(cancel|stop|forget|remove|clear|delete)\b/i -> "cancel"
      request =~ ~r/\b(my|any|what|which|list|show)\b.*\b(reminders?|scheduled|schedules?|cron ?jobs?|alarms?)\b/i -> "list"
      request =~ ~r/\bremind\b|\breminder\b|\balarm\b/i -> "remind"
      match?({:ok, _, _}, at(request, NaiveDateTime.local_now())) -> "look"
      true -> nil
    end
  end

  @doc "When, as `{:ok, when, the rest of the request}` or `{:error, why}`. `when` is kept as plain JSON."
  def at(request, now) do
    Enum.find_value(
      [&cron/2, &again/2, &after_while/2, &once/2],
      {:error, "Say when, such as: in 20 minutes, tomorrow at 9, or every weekday at 9."},
      fn f -> f.(request, now) end
    )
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
          {:ok, %{"each" => combine(lists), "says" => "cron #{said}"}, cut(request, said)}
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

        if minutes in 5..1440,
          do: {:ok, %{"seconds" => minutes * 60, "says" => "every #{long(minutes)}"}, cut(request, hd(m))},
          else: {:error, "From every 5 minutes to every day."}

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

        {:ok, %{"each" => each, "says" => "#{what} at #{h}:#{pad(min)}"}, request |> cut(said) |> cut(hd(m))}

      true ->
        nil
    end
  end

  defp after_while(request, now) do
    case Regex.run(~r/\bin\s+(an?|half an|\d+)\s+(min|minute|hour|day|week)s?\b/i, request) do
      [said, n, unit] ->
        one = @units[String.downcase(unit)]

        minutes =
          case String.downcase(n) do
            "half an" -> div(one, 2)
            a when a in ["a", "an"] -> one
            n -> String.to_integer(n) * one
          end

        # launchd works in whole minutes, so it's never early.
        later = NaiveDateTime.add(now, minutes * 60 + 59)
        if minutes > 0, do: single(later, now, cut(request, said)), else: {:error, "That's now."}

      nil ->
        nil
    end
  end

  defp once(request, now) do
    today = NaiveDateTime.to_date(now)
    day = Regex.run(~r/\b(?:on\s+|next\s+|this\s+)?(today|tonight|tomorrow|#{Enum.join(@days, "|")})\b/i, request)

    dated =
      Regex.run(
        ~r/\b(?:on\s+)?(?:the\s+)?(?:(20\d\d)-(\d\d)-(\d\d)|(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?(#{Enum.join(@months, "|")})\w*)\b/i,
        request
      )

    {h, m, said} = clock(request, nil) || {nil, nil, nil}

    date =
      cond do
        dated -> date(dated, today)
        day -> named(String.downcase(Enum.at(day, 1)), today)
        true -> today
      end

    cond do
      day == nil and dated == nil and h == nil ->
        nil

      date == nil ->
        {:error, "That isn't a date."}

      true ->
        {h, m} = {h || if(day && hd(day) =~ ~r/tonight/i, do: 20, else: 9), m || 0}
        # "Tonight at 8" is in the evening.
        h = if day != nil and hd(day) =~ ~r/tonight/i and h < 12, do: h + 12, else: h
        at = NaiveDateTime.new!(date, Time.new!(h, m, 0))
        at = if NaiveDateTime.compare(at, now) == :lt and day == nil and dated == nil, do: NaiveDateTime.add(at, 86_400), else: at
        rest = request |> cut(said) |> cut(day && hd(day)) |> cut(dated && hd(dated))
        single(at, now, rest)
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
      # Nothing it knows says when, which a model may read: see `planned/5`.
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

  @doc "What the model's given to read: when it is now, and the request."
  def reading(request, now \\ NaiveDateTime.local_now()),
    do: "Now: #{Calendar.strftime(now, "%A %Y-%m-%d %H:%M")}\n#{request}"

  @doc """
  The plan for what a model read a request as, checked as strictly as the words
  are: `{"kind": "once", "at": "2026-12-13T09:00", "text": "..."}` or
  `{"kind": "cron", "cron": "0 9 * * 1-5", "text": "..."}`. The time must be
  ahead and within a year, the cron line one launchd can keep to, and every word
  of the text said in the request. Anything else is turned down with `{:error, why}`.
  """
  def planned(command, said, request, run, now \\ NaiveDateTime.local_now())

  def planned(command, %{"kind" => kind, "text" => text} = said, request, run, now)
      when command in ["remind", "look"] and is_binary(text) do
    with :ok <- if(Map.keys(said) -- ["kind", "at", "cron", "text"] == [], do: :ok, else: {:error, "Whittle couldn't tell when."}),
         :ok <- if(Whittle.Reads.grounded?(text, request), do: :ok, else: {:error, "Whittle couldn't tell what to say."}),
         {:ok, at} <- read_when(kind, said, now),
         {:ok, what} <- what(command, text, run) do
      job(command, at, what, now)
    end
  end

  def planned(_, _, _, _, _),
    do: {:error, "Whittle couldn't tell when. Say when, such as: in 20 minutes, tomorrow at 9, or every weekday at 9."}

  defp read_when("once", %{"at" => at, "cron" => nil}, now), do: read_when("once", %{"at" => at}, now)

  defp read_when("once", %{"at" => <<_::binary-10, "T", _::binary-5>> = at} = said, now) when not is_map_key(said, "cron") do
    case NaiveDateTime.from_iso8601(at <> ":00") do
      {:ok, at} ->
        case single(at, now, "") do
          {:ok, at, _} -> {:ok, at}
          error -> error
        end

      _ ->
        {:error, "That isn't a date."}
    end
  end

  defp read_when("cron", %{"cron" => line} = said, now) when is_binary(line) and not is_map_key(said, "at") do
    if line =~ ~r/\A\S+( \S+){4}\z/ do
      case cron(line, now) do
        {:ok, at, _} -> {:ok, at}
        {:error, why} -> {:error, why}
        nil -> {:error, "That isn't a time cron understands."}
      end
    else
      {:error, "That isn't a time cron understands."}
    end
  end

  defp read_when(_, _, _), do: {:error, "Whittle couldn't tell when."}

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

  defp what("remind", rest, _) do
    text =
      rest
      |> String.replace(~r/\A\W*(please\s+|can you\s+)?(remind me|set (a|an) (reminder|alarm)|reminder|alarm)\b/i, "")
      |> String.trim()
      |> String.replace(~r/\A(to|that|about|for)\b/i, "")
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
