defmodule Whittle.Reads.Data do
  @moduledoc """
  What a reader is taught from, as `%{"input" => request, "answer" => JSON}`:

    * its own examples, from its model.json
    * requests made here from patterns, whose answers the code works out: for
      the clock, places from the Mac's own zone list, misspelt, and countries
      with one time zone; for the scheduler, days, dates, times and how often;
      for curl, made-up addresses and what to do with them
    * requests the large model writes, as the decider's are written (see
      `Whittle.Decider.Generate`), each read again, blind, by it, and kept only
      if both readings are the same. For the clock it only names places and
      their zones, and the requests are made here.

  Every answer must pass the same checks what the reader says does, at the
  time Whittle would ask it. A model's tests.json is never taught from: what's
  made or written that's the same as a test, once addresses, numbers and times
  are taken out, or shares most of its words with one, is dropped.
  """
  alias Whittle.{Calc, Clock, Curl, Jobs, Reads}
  alias Whittle.Decider.Generate
  alias Whittle.Reads.Score

  @most 900

  @write "You write test data, one to a line, numbered."

  @now_said [
    "what time is it in {p}",
    "time in {p}",
    "whats the time in {p}",
    "what's the time in {p} right now",
    "current time {p}",
    "is it late in {p}",
    "is it morning in {p} yet",
    "how late is it over in {p}",
    "time in {p} pls",
    "{p} time now",
    "what hour is it in {p}",
    "the clock in {p}",
    "wat time is it in {p}",
    "is it dark in {p} yet",
    "what's the time in {p} at the moment",
    "whats the local time in {p}",
    "tell me the time in {p}",
    "do you know what time it is in {p}"
  ]
  @two_said ["time in {p} and {q}", "what time is it in {p} and in {q}", "{p} and {q} times", "whats the time in {p} and {q} rn"]
  @convert_said [
    "{t} in {p}, what's that in {q}",
    "{t} {p} in {q}",
    "{t} in {p} in {q}",
    "if it's {t} in {p} what time is it in {q}",
    "what is {t} {p} time in {q}",
    "convert {t} {p} to {q}",
    "{t} in {p} is what in {q}",
    "{t} {p} time to {q} time",
    "whats {t} in {p} for someone in {q}"
  ]
  @to_here ["if it's {t} in {p} what is it here", "{t} in {p} in my time", "what's {t} {p} time for me", "{t} {p} to local time"]
  @from_here ["{t} here in {q}", "{t} my time in {q}", "when it's {t} here what time is it in {q}", "my {t} in {q} time"]
  @times [
    {"3pm", "15:00"},
    {"9am", "09:00"},
    {"7:30 pm", "19:30"},
    {"11am", "11:00"},
    {"17:00", "17:00"},
    {"08:15", "08:15"},
    {"noon", "12:00"},
    {"midnight", "00:00"},
    {"6 pm", "18:00"},
    {"10:45am", "10:45"},
    {"1pm", "13:00"},
    {"4:30pm", "16:30"},
    {"22:00", "22:00"},
    {"8am", "08:00"}
  ]

  @curl_said [
    {"up",
     [
       "is {u} up",
       "is {u} down",
       "{u} status",
       "is {u} working right now",
       "how fast is {u}",
       "is {u} online",
       "can you reach {u}",
       "check {u} is responding",
       "{u} up?",
       "is {u} slow today"
     ]},
    {"get",
     [
       "fetch {u}",
       "get {u}",
       "show me {u}",
       "what's on {u}",
       "curl {u}",
       "read {u}",
       "open {u} and show me what it says",
       "what does {u} give back"
     ]},
    {"headers",
     [
       "headers of {u}",
       "show the response headers for {u}",
       "what content type does {u} send",
       "what web server does {u} run",
       "what headers come back from {u}"
     ]},
    {"redirects",
     ["where does {u} redirect", "follow the redirects of {u}", "where does {u} end up", "does {u} redirect anywhere"]},
    {"certificate",
     [
       "when does the cert for {u} expire",
       "check the ssl certificate of {u}",
       "who issued {u}'s certificate",
       "is the tls cert on {u} ok",
       "{u} certificate expiry"
     ]}
  ]
  @curl_none [
    "who owns {u}",
    "buy a ticket on {u}",
    "sign me in to {u}",
    "how much is {u} worth",
    "what's {u}'s phone number",
    "register an account on {u}",
    "is {u} a good company",
    "how old is the domain {u}",
    "what country is {u} from",
    "leave a review for {u}"
  ]

  @doc """
  The rows for `kit`, split into those taught from and those it's checked
  against while it's taught. `ask` is the large model, as
  `Whittle.Decider.Generate.with_writer/1` gives it, or nil to go without.
  Returns `%{"train", "valid", "counts"}`.
  """
  def build(kit, tests, ask, say \\ fn _ -> :ok end) do
    part = Score.part(kit)
    reads = Reads.drafted(kit)
    seed(kit)

    own = for [i, a] <- reads.examples, do: %{"input" => i, "answer" => a, "from" => "own"}
    made = made(part, ask, tests, say)
    written = if ask, do: written(part, kit, ask, say), else: []

    held = Enum.map(tests, &hd/1)
    candidates = made ++ written
    valid = Enum.filter(candidates, &right?(part, &1))
    fresh = valid |> Enum.reject(&near?(&1["input"], held)) |> Enum.uniq_by(&Generate.normal(&1["input"]))

    kept =
      own ++
        (fresh
         |> Enum.reject(&(Generate.normal(&1["input"]) in Enum.map(own, fn o -> Generate.normal(o["input"]) end)))
         |> Enum.shuffle()
         |> Enum.take(@most))

    {check, teach} = kept |> Enum.shuffle() |> Enum.split(max(20, div(length(kept), 12)))
    # Its own examples are always taught.
    {own_check, check} = Enum.split_with(check, &(&1["from"] == "own"))

    counts = %{
      "made" => length(made),
      "written" => length(written),
      "passed" => length(valid),
      "near_tests" => length(valid) - length(Enum.reject(valid, &near?(&1["input"], held))),
      "kept" => length(kept),
      "own" => length(own)
    }

    %{"train" => teach ++ own_check, "valid" => check, "counts" => counts}
  end

  defp seed(kit), do: :rand.seed(:exsss, {:erlang.phash2(kit["name"]), 7, 11})

  ## Checked as Whittle checks what a reader says

  # When the checks are run: early in a day, so "today at 9" is still ahead.
  @at ~N[2026-12-12 00:30:00]

  @doc "Whether `row`'s answer is one Whittle takes for its request, or, for unknown, one it turns down."
  def right?(part, %{"input" => request, "answer" => answer}) do
    case JSON.decode(answer) do
      {:ok, %{"unknown" => true} = said} when map_size(said) == 1 -> true
      {:ok, %{} = said} -> takes?(part, said, request)
      _ -> false
    end
  end

  defp takes?("clock", said, request) do
    command = if is_map_key(said, "at"), do: "convert", else: "now"
    ok = match?({:ok, _}, Clock.planned(command, said, request, &Score.run_fixed/2))
    # A time the words say must be the one read.
    ok and (command == "now" or Clock.said_time(request) in [nil, said["at"]])
  end

  defp takes?("calc", said, request), do: match?({:ok, _}, Calc.planned("calculate", said, request, nil))

  defp takes?("jobs", said, request), do: match?({:ask, _, _}, Jobs.planned("remind", said, request, &Score.run_fixed/2, @at))

  defp takes?("curl", said, request) do
    case Curl.planned(said, request) do
      {:ok, kind, _, _} -> kind == said["do"]
      _ -> false
    end
  end

  @stop ~w(a an the to of in on at for and or me my i is it its what whats what's time remind please pls rn now)

  @doc """
  Whether a request is too like one of `tests`: the same once addresses,
  numbers and times are taken out, or most of the same words.
  """
  def near?(request, tests) do
    shape = shape(request)
    words = content(request)

    Enum.any?(tests, fn test ->
      t = content(test)
      shape == shape(test) or (words != MapSet.new() and jaccard(words, t) >= 0.6)
    end)
  end

  defp shape(text) do
    text
    |> String.downcase()
    |> String.replace(~r/\S*\.[a-z]{2,}\S*/, " URL ")
    |> String.replace(~r/\d+(:\d+)?\s?(am|pm)?/, " N ")
    |> Generate.normal()
  end

  defp content(text),
    do: Regex.scan(~r/[\p{L}\p{N}.']+/u, String.downcase(text)) |> List.flatten() |> Kernel.--(@stop) |> MapSet.new()

  defp jaccard(a, b), do: MapSet.size(MapSet.intersection(a, b)) / max(1, MapSet.size(MapSet.union(a, b)))

  @doc "An answer as the reader's examples write it: keys in this order, and a space after each comma and colon."
  def line(pairs) when is_list(pairs) and is_tuple(hd(pairs)),
    do: "{" <> Enum.map_join(pairs, ", ", fn {k, v} -> JSON.encode!(k) <> ": " <> line(v) end) <> "}"

  def line([]), do: "[]"
  def line(list) when is_list(list), do: "[" <> Enum.map_join(list, ", ", &line/1) <> "]"
  def line(%{} = map), do: map |> Enum.sort() |> line()
  def line(v), do: JSON.encode!(v)

  defp row(input, pairs, from \\ "made"), do: %{"input" => input, "answer" => line(pairs), "from" => from}

  defp fill(template, values), do: Enum.reduce(values, template, fn {k, v}, t -> String.replace(t, "{#{k}}", v) end)

  ## The clock

  defp made("clock", ask, tests, say) do
    # Only the cities the zones are named after: the words' other names, such as portland, can be more than one place.
    known =
      Clock.known()
      |> Enum.filter(fn {name, zone} ->
        name =~ ~r/\A[a-z]{5,}( [a-z]+)?\z/ and
          zone |> String.split("/") |> List.last() |> String.downcase() |> String.replace("_", " ") == name
      end)

    countries = countries()
    extra = if ask, do: places_written(ask, tests, say), else: []
    unknown = unknown_places(ask, tests, say)

    misspelt = for {name, zone} <- Enum.take_random(known, 120), typo = typo(name), Clock.places(typo) == [], do: {typo, zone}
    clean = Enum.take_random(known, 40)
    # No place a test names, however it's spelt.
    places = Enum.reject(misspelt ++ Enum.take_random(countries, 120) ++ extra ++ clean, &tested?(elem(&1, 0), tests))

    now =
      for {p, zone} <- places,
          do: row(fill(Enum.random(@now_said), p: cased(p)), [{"places", [zone]}])

    two =
      for _ <- 1..40,
          [{p, a}, {q, b}] = Enum.take_random(places, 2),
          a != b,
          do: row(fill(Enum.random(@two_said), p: cased(p), q: cased(q)), [{"places", [a, b]}])

    convert =
      for _ <- 1..160, [{p, a}, {q, b}] = Enum.take_random(places, 2), a != b do
        {said, hm} = Enum.random(@times)

        case Enum.random([:to, :to, :to, :here, :from_here]) do
          :to -> row(fill(Enum.random(@convert_said), t: said, p: cased(p), q: cased(q)), [{"from", a}, {"to", [b]}, {"at", hm}])
          :here -> row(fill(Enum.random(@to_here), t: said, p: cased(p)), [{"from", a}, {"to", ["here"]}, {"at", hm}])
          :from_here -> row(fill(Enum.random(@from_here), t: said, q: cased(q)), [{"from", "here"}, {"to", [b]}, {"at", hm}])
        end
      end

    nowhere = for p <- unknown, do: row(fill(Enum.random(@now_said), p: p), [{"unknown", true}])

    now ++ two ++ convert ++ nowhere
  end

  defp made("jobs", _, _, _), do: schedule()
  defp made("curl", _, _, _), do: curl()
  defp made("calc", _, _, _), do: calc()

  defp cased(name) do
    case :rand.uniform(4) do
      1 -> name |> String.split() |> Enum.map_join(" ", &String.capitalize/1)
      _ -> name
    end
  end

  # A letter dropped, doubled or swapped, as people type.
  defp typo(name) do
    letters = String.graphemes(name)
    i = :rand.uniform(length(letters) - 2)

    case :rand.uniform(3) do
      1 -> List.delete_at(letters, i)
      2 -> List.insert_at(letters, i, Enum.at(letters, i))
      3 -> letters |> List.replace_at(i, Enum.at(letters, i + 1)) |> List.replace_at(i + 1, Enum.at(letters, i))
    end
    |> Enum.join()
    |> then(&if(&1 == name, do: name <> "e", else: &1))
  end

  # Countries with one time zone, from the Mac's own lists.
  defp countries do
    names =
      for line <- read_tab("iso3166.tab"),
          [code, name] <- [String.split(line, "\t")],
          into: %{},
          do: {code, String.downcase(name)}

    "zone.tab"
    |> read_tab()
    |> Enum.map(&String.split(&1, "\t"))
    |> Enum.group_by(&Enum.at(&1, 0), &Enum.at(&1, 2))
    |> Enum.flat_map(fn
      {code, [zone]} -> if (n = names[code]) && n =~ ~r/\A[a-z ]+\z/ && Clock.zone?(zone), do: [{n, zone}], else: []
      _ -> []
    end)
  end

  defp read_tab(file) do
    case File.read(Path.join("/usr/share/zoneinfo", file)) do
      {:ok, text} -> text |> String.split("\n") |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
      _ -> []
    end
  end

  @fiction ~w(hogwarts gotham wakanda mordor asgard westeros neverland rivendell hyrule tatooine arrakis krypton lilliput
              camelot oz)
  @nowhere [
    "the kitchen",
    "my car",
    "the gym",
    "the cloud",
    "the moon",
    "mars",
    "the server room",
    "the party",
    "my desk",
    "the beach"
  ]
  @ambiguous [
    "san jose",
    "victoria",
    "kingston",
    "georgetown",
    "santa cruz",
    "valencia",
    "salem",
    "richmond",
    "newport",
    "cordoba"
  ]

  defp unknown_places(ask, tests, say) do
    written =
      if ask do
        case ask.(
               @write,
               "List 30 places that aren't real: made-up places, and places from books, films and games. One to a line, numbered, and nothing else.",
               :write
             ) do
          {:ok, text} -> text |> Generate.numbered() |> Map.values() |> Enum.map(&String.downcase/1)
          _ -> []
        end
      else
        []
      end

    all = Enum.uniq(@fiction ++ @nowhere ++ @ambiguous ++ written)
    kept = Enum.reject(all, fn p -> Clock.places(p) != [] or tested?(p, tests) end)
    say.("  #{length(kept)} places that aren't one, #{length(written)} of them written")
    kept
  end

  # Places the words don't know, and their zones: written by the large model, and named again by it, blind.
  @doc "Places the words don't know, and their zones, from the large model, kept if it names each zone again, blind."
  def places_written(ask, tests, say) do
    asks = [
      "regions, states, provinces and islands in the Americas",
      "regions, provinces and islands in Europe and Africa, and cities that aren't capitals",
      "regions, provinces and islands in Asia and Oceania, and cities that aren't capitals",
      "nicknames people use for places, such as the big apple, and famous towns"
    ]

    written =
      Enum.flat_map(asks, fn about ->
        prompt =
          "List 30 places people might ask the time in: #{about}. Not big cities. Only places with a single time zone. Give each with its IANA time zone, one to a line, numbered, as:\n1. tuscany => Europe/Rome\n2. queensland => Australia/Brisbane\nNothing else."

        case ask.(@write, prompt, :write) do
          {:ok, text} -> for {_, line} <- Generate.numbered(text), [p, z] <- [named(line)], do: {p, z}
          _ -> []
        end
      end)
      |> Enum.filter(fn {p, z} -> p =~ ~r/\A[a-z][a-z .'-]{2,30}\z/ and Clock.zone?(z) and Clock.places(p) == [] end)
      |> Enum.uniq_by(&elem(&1, 0))
      |> Enum.reject(fn {p, _} -> tested?(p, tests) end)

    agreed =
      written
      |> Enum.chunk_every(20)
      |> Enum.flat_map(fn batch ->
        listed = batch |> Enum.with_index(1) |> Enum.map_join("\n", fn {{p, _}, i} -> "#{i}. #{p}" end)

        prompt =
          "#{listed}\n\nGive the IANA time zone of each place, with the same numbers, as: 1. Area/City. If a place has more than one time zone, or isn't real, say unknown. Nothing else."

        case ask.("You know the world's time zones.", prompt, :check) do
          {:ok, text} ->
            said = Generate.numbered(text)
            for {{p, z}, i} <- Enum.with_index(batch, 1), zone_in(said[i] || "") == z, do: {p, z}

          _ ->
            []
        end
      end)

    say.("  #{length(agreed)} of #{length(written)} places the large model named agreed when it named them again")
    agreed
  end

  @doc "Whether a test names `place`, or something spelt nearly the same, such as marrakesh for marrakech."
  def tested?(place, tests) do
    Enum.any?(tests, fn [request | _] ->
      words = Regex.scan(~r/[\p{L}]+/u, String.downcase(request)) |> List.flatten()
      said = words ++ Enum.map(Enum.chunk_every(words, 2, 1, :discard), &Enum.join(&1, " "))
      Enum.any?(said, &(String.length(&1) >= 4 and String.jaro_distance(&1, place) >= 0.85))
    end)
  end

  # "place => Zone", or "place, Zone", or "place - Zone", as a model writes it.
  defp named(line) do
    with zone when is_binary(zone) <- zone_in(line),
         [place | _] <- String.split(line, zone, parts: 2),
         place =
           place
           |> String.replace(~r/(=>|[,:\-\x{2013}\x{2014}(]|\s)+\z/u, "")
           |> String.trim("*")
           |> String.trim()
           |> String.downcase(),
         true <- place != "" do
      [place, zone]
    else
      _ -> nil
    end
  end

  defp zone_in(text) do
    case Regex.run(~r/\b([A-Z][A-Za-z]+\/[A-Za-z_+\-]+(?:\/[A-Za-z_+\-]+)?)/, text) do
      [_, zone] -> zone
      _ -> nil
    end
  end

  ## The scheduler

  @tasks [
    "call the bank",
    "water the plants",
    "take my vitamins",
    "pay the rent",
    "check the oven",
    "go for a run",
    "feed the cat",
    "send the report",
    "book a haircut",
    "renew my license",
    "buy milk",
    "stretch",
    "drink water",
    "review the pull requests",
    "back up the laptop",
    "email sara",
    "pick up the dry cleaning",
    "charge my headphones",
    "take out the recycling",
    "submit my timesheet",
    "move the car",
    "check the build",
    "update the budget",
    "order more coffee",
    "walk the dog",
    "clean the fridge",
    "call grandpa",
    "practice guitar",
    "read for an hour",
    "check the mail",
    "start the dishwasher",
    "join the standup",
    "file the expenses",
    "change the sheets",
    "post the parcel",
    "ring the plumber",
    "prep dinner",
    "lock the back door",
    "turn off the heater",
    "text mia happy birthday"
  ]
  @days ~w(monday tuesday wednesday thursday friday saturday sunday)
  @months ~w(january february march april may june july august september october november december)

  # A time, as said, and as HH:MM.
  defp timed do
    h = Enum.random(1..12)
    m = Enum.random([0, 0, 0, 15, 30, 45, 10, 20])
    pm = Enum.random([true, false])
    hh = rem(h, 12) + if(pm, do: 12, else: 0)
    minutes = if m > 0, do: ":#{pad(m)}", else: ""
    half = if pm, do: "pm", else: "am"

    case Enum.random(1..6) do
      1 -> {"#{h}#{minutes}#{half}", "#{pad(hh)}:#{pad(m)}"}
      2 -> {"#{h}#{minutes} #{half}", "#{pad(hh)}:#{pad(m)}"}
      3 -> {"#{pad(hh)}:#{pad(m)}", "#{pad(hh)}:#{pad(m)}"}
      4 -> {"#{hh}:#{pad(m)}", "#{pad(hh)}:#{pad(m)}"}
      5 -> in_words()
      6 -> Enum.random([{"noon", "12:00"}, {"midnight", "00:00"}, {"#{h}#{half}", "#{pad(hh)}:00"}])
    end
  end

  # Half past 3, quarter to 6: in the afternoon from 1 to 6, as people mean.
  defp in_words do
    h = Enum.random(2..11)
    pm = if h <= 6, do: 12, else: 0

    case Enum.random(1..3) do
      1 -> {"half past #{h}", "#{pad(h + pm)}:30"}
      2 -> {"quarter past #{h}", "#{pad(h + pm)}:15"}
      3 -> {"quarter to #{h}", "#{pad(h - 1 + pm)}:45"}
    end
  end

  defp pad(n), do: n |> to_string() |> String.pad_leading(2, "0")

  defp ordinal(n) do
    suffix =
      cond do
        n in 11..13 -> "th"
        rem(n, 10) == 1 -> "st"
        rem(n, 10) == 2 -> "nd"
        rem(n, 10) == 3 -> "rd"
        true -> "th"
      end

    "#{n}#{suffix}"
  end

  # The request, the request's when and its task in either order.
  defp remind(when_said, task) do
    case :rand.uniform(6) do
      1 -> "#{when_said} remind me to #{task}"
      2 -> "remind me #{when_said} to #{task}"
      3 -> "remind me to #{task} #{when_said}"
      4 -> "set a reminder #{when_said} to #{task}"
      5 -> "ping me #{when_said} to #{task}"
      6 -> "#{when_said} remind me to #{task}"
    end
  end

  defp schedule do
    after_while =
      for _ <- 1..90 do
        {said, pieces} =
          Enum.random([
            fn ->
              n = Enum.random([5, 10, 15, 20, 25, 30, 40, 45, 90])
              {"in #{n} #{Enum.random(["minutes", "mins", "min"])}", [{"minutes", n}]}
            end,
            fn ->
              n = Enum.random(2..12)
              {"in #{n} hours", [{"hours", n}]}
            end,
            fn -> {"in an hour", [{"hours", 1}]} end,
            fn -> {"in half an hour", [{"minutes", 30}]} end,
            fn -> {"in an hour and a half", [{"hours", 1}, {"minutes", 30}]} end,
            fn ->
              n = Enum.random(2..5)
              {"in #{n} and a half hours", [{"hours", n}, {"minutes", 30}]}
            end,
            fn ->
              n = Enum.random(2..6)
              {"in #{n} days", [{"days", n}]}
            end,
            fn -> {"in a day", [{"days", 1}]} end,
            fn ->
              h = Enum.random(1..3)
              m = Enum.random([10, 15, 20, 45])
              {"in #{h} hours and #{m} minutes", [{"hours", h}, {"minutes", m}]}
            end
          ]).()

        task = Enum.random(@tasks)
        row(remind(said, task), [{"in", pieces}, {"text", task}])
      end

    on_day =
      for _ <- 1..130 do
        task = Enum.random(@tasks)

        {day_said, on} =
          Enum.random([
            {"tomorrow", "tomorrow"},
            {"tmrw", "tomorrow"},
            {"today", "today"} | for(d <- @days, w <- ["", "on ", "next ", "this "], do: {w <> d, d})
          ])

        case Enum.random([:time, :time, :part, :none]) do
          :time ->
            {t, hm} = timed()

            row(remind(Enum.random(["#{day_said} at #{t}", "at #{t} #{day_said}"]), task), [
              {"on", on},
              {"time", hm},
              {"text", task}
            ])

          :part ->
            {part, hm} = Enum.random([{"morning", "09:00"}, {"evening", "18:00"}])
            row(remind("#{day_said} #{part}", task), [{"on", on}, {"time", hm}, {"text", task}])

          :none ->
            row(remind(day_said, task), [{"on", on}, {"text", task}])
        end
      end

    tonight =
      for _ <- 1..20 do
        task = Enum.random(@tasks)
        h = Enum.random(7..11)
        night = Enum.random(["tonight", "tonite", "this evening"])

        row(remind(Enum.random(["#{night} at #{h}", "at #{h}pm #{night}"]), task), [
          {"on", "today"},
          {"time", "#{h + 12}:00"},
          {"text", task}
        ])
      end

    dated =
      for _ <- 1..90 do
        task = Enum.random(@tasks)
        d = Enum.random(1..28)
        m = Enum.random(1..12)
        month = Enum.at(@months, m - 1)
        short = String.slice(month, 0, 3)
        {t, hm} = timed()

        case Enum.random(1..5) do
          1 -> row(remind("on the #{ordinal(d)}", task), [{"day", d}, {"text", task}])
          2 -> row(remind("on the #{ordinal(d)} at #{t}", task), [{"day", d}, {"time", hm}, {"text", task}])
          3 -> row(remind("on #{month} #{d}", task), [{"day", d}, {"month", m}, {"text", task}])
          4 -> row(remind("on #{d} #{short} at #{t}", task), [{"day", d}, {"month", m}, {"time", hm}, {"text", task}])
          5 -> row(remind("on the #{ordinal(d)} of #{month}", task), [{"day", d}, {"month", m}, {"text", task}])
        end
      end

    at_time =
      for _ <- 1..60 do
        task = Enum.random(@tasks)
        {t, hm} = timed()
        row(remind("at #{t}", task), [{"time", hm}, {"text", task}])
      end

    again =
      for _ <- 1..150 do
        task = Enum.random(@tasks)
        {t, hm} = timed()

        {said, every} =
          Enum.random([
            {Enum.random(["every weekday", "on weekdays", "each workday", "every working day"]), "weekday"},
            {Enum.random(["every weekend", "on weekends", "weekends"]), "weekend"},
            {Enum.random(["every day", "daily", "each day"]), "day"},
            (fn ->
               d = Enum.random(@days)
               {Enum.random(["every #{d}", "#{d}s", "each #{d}"]), d}
             end).(),
            (fn ->
               [a, b] = Enum.take_random(@days, 2)
               {"every #{a} and #{b}", Enum.filter(@days, &(&1 in [a, b]))}
             end).()
          ])

        case Enum.random([:time, :time, :none]) do
          :time -> row(remind("#{said} at #{t}", task), [{"every", every}, {"time", hm}, {"text", task}])
          :none -> row(remind(said, task), [{"every", every}, {"text", task}])
        end
      end

    parts =
      for _ <- 1..25 do
        task = Enum.random(@tasks)

        {said, every, hm} =
          Enum.random([
            {"every morning", "day", "09:00"},
            {"each evening", "day", "18:00"},
            {"weekday mornings", "weekday", "09:00"}
          ])

        row(remind(said, task), [{"every", every}, {"time", hm}, {"text", task}])
      end

    monthly =
      for _ <- 1..50 do
        task = Enum.random(@tasks)
        d = Enum.random(1..28)
        {t, hm} = timed()

        case Enum.random(1..4) do
          1 ->
            row(remind("on the #{ordinal(d)} of every month", task), [{"every", "month"}, {"day", d}, {"text", task}])

          2 ->
            row(remind("monthly on the #{ordinal(d)}", task), [{"every", "month"}, {"day", d}, {"text", task}])

          3 ->
            row(remind("on the #{ordinal(d)} of each month at #{t}", task), [
              {"every", "month"},
              {"day", d},
              {"time", hm},
              {"text", task}
            ])

          4 ->
            row(remind("every month on the #{ordinal(d)}", task), [{"every", "month"}, {"day", d}, {"text", task}])
        end
      end

    often =
      for _ <- 1..60 do
        task = Enum.random(@tasks)

        {said, pieces} =
          Enum.random([
            fn ->
              n = Enum.random([5, 10, 15, 20, 30, 45])
              {"every #{n} minutes", [{"minutes", n}]}
            end,
            fn ->
              n = Enum.random(2..8)
              {"every #{n} hours", [{"hours", n}]}
            end,
            fn -> {"every hour", [{"hours", 1}]} end,
            fn -> {"hourly", [{"hours", 1}]} end,
            fn -> {"every half hour", [{"minutes", 30}]} end
          ]).()

        row(remind(said, task), [{"every", pieces}, {"text", task}])
      end

    never =
      for _ <- 1..50 do
        task = Enum.random(@tasks)

        said =
          Enum.random([
            "remind me to #{task}",
            "set a reminder to #{task}",
            "remind me about #{task} sometime",
            "remind me yesterday to #{task}",
            "remind me last #{Enum.random(@days)} to #{task}",
            "remind me an hour ago to #{task}",
            "remind me later to #{task}",
            "remind me soon to #{task}"
          ])

        row(said, [{"unknown", true}])
      end

    after_while ++ on_day ++ tonight ++ dated ++ at_time ++ again ++ parts ++ monthly ++ often ++ never
  end

  ## Curl

  @hosts ~w(acme.com shop.acme.io api.foo.dev status.bar.org docs.widget.co blog.example.net api.weather.app files.hub.dev
            portal.myco.com news.site.org cdn.pics.io app.notes.so api.trains.eu data.city.gov)
  @paths ["", "", "/api", "/v1/items", "/health", "/users/42", "/feed.json", "/login", "/status", "/orders"]
  @files ["app.dmg", "report.pdf", "data.csv", "backup.zip", "logo.png", "notes.txt"]

  defp curl do
    url = fn ->
      host = Enum.random(@hosts)
      path = Enum.random(@paths)
      {host <> path, "https://" <> host <> path}
    end

    said = fn {bare, full} -> if :rand.uniform(3) == 1, do: full, else: bare end

    simple =
      for _ <- 1..330 do
        {kind, templates} = Enum.random(@curl_said)
        u = url.()
        row(fill(Enum.random(templates), u: said.(u)), [{"do", kind}, {"url", elem(u, 1)}])
      end

    sends =
      for _ <- 1..90 do
        u = url.()

        {name, value} =
          Enum.random([
            {"name", "ana"},
            {"title", "buy milk"},
            {"status", "done"},
            {"color", "red"},
            {"qty", 3},
            {"brightness", 40},
            {"city", "porto"}
          ])

        shown = if is_binary(value), do: value, else: to_string(value)
        method = Enum.random(["POST", "POST", "PUT", "PATCH"])

        template =
          case method do
            "POST" ->
              Enum.random([
                "post #{name} #{shown} to {u}",
                "create an item with #{name} #{shown} at {u}",
                "add one with #{name} #{shown} to {u}",
                "send #{name} #{shown} to {u}"
              ])

            m ->
              Enum.random([
                "#{String.downcase(m)} #{name} #{shown} to {u}",
                "#{String.downcase(m)} #{name} #{shown} on {u}",
                "#{m} {u} with #{name} #{shown}"
              ])
          end

        row(fill(template, u: said.(u)), [{"do", "send"}, {"url", elem(u, 1)}, {"method", method}, {"body", [{name, value}]}])
      end

    saves =
      for _ <- 1..50 do
        host = Enum.random(@hosts)
        full = "https://#{host}/files/#{Enum.random(@files)}"

        row(
          fill(Enum.random(["download {u}", "save {u}", "grab {u}", "get me the file at {u}", "save a copy of {u}"]), u: full),
          [{"do", "save"}, {"url", full}]
        )
      end

    headers =
      for _ <- 1..30 do
        {_, full} = url.()

        {k, v} =
          Enum.random([{"Accept", "text/csv"}, {"Accept", "application/xml"}, {"Accept-Language", "pt"}, {"X-Mode", "test"}])

        row(fill(Enum.random(["get {u} with header #{k}: #{v}", "fetch {u} sending #{k}: #{v}"]), u: full), [
          {"do", "get"},
          {"url", full},
          {"headers", [{k, v}]}
        ])
      end

    nothing =
      for _ <- 1..70 do
        {bare, _} = url.()
        row(fill(Enum.random(@curl_none), u: bare), [{"unknown", true}])
      end

    simple ++ sends ++ saves ++ headers ++ nothing
  end

  ## Sums

  # Each with the sum it is, in the request's own numbers: the reader never works one out.
  @calc_said [
    {"split a {m} bill between {n} people", "{m} / {n}"},
    {"split {m} {n} ways", "{m} / {n}"},
    {"we owe {m} and there are {n} of us, how much each", "{m} / {n}"},
    {"split {m} between {n} people with a {p}% tip", "({m} + {p}%) / {n}"},
    {"{n} of us, bill is {m}, adding {p}% tip, what does each pay", "({m} + {p}%) / {n}"},
    {"whats a {p}% tip on {m}", "{p}% of {m}"},
    {"how much is a {p} percent tip on a {m} bill", "{p}% of {m}"},
    {"{m} with {p}% off, what do i pay", "{m} - {p}%"},
    {"price is {m} but theres a {p}% discount", "{m} - {p}%"},
    {"{m} plus {p}% vat", "{m} + {p}%"},
    {"add {p}% tax to {m}", "{m} + {p}%"},
    {"i earn {m} an hour, how much for {n} hours", "{m} * {n}"},
    {"{n} tickets at {m} each, what's the total", "{n} * {m}"},
    {"if one costs {m} how much do {n} cost", "{m} * {n}"},
    {"my battery is at {p}%, how long will it last at {q}% an hour", "{p} / {q}"},
    {"i had {a} and spent {b}, how much is left", "{a} - {b}"},
    {"i drove {a} km today and {b} km yesterday, how far in all", "{a} + {b}"},
    {"the rent went from {a} to {b}, how much more is that", "{b} - {a}"},
    {"{a} people in {n} teams, how many in each", "{a} / {n}"}
  ]
  @calc_none [
    "what's the capital of france",
    "is 7 a lucky number",
    "how many people live in tokyo",
    "what's the best way to learn maths",
    "how old is the universe",
    "who invented the calculator",
    "what's my bank balance",
    "how much does a tesla cost",
    "what's the exchange rate for euros",
    "explain how compound interest works"
  ]

  defp calc do
    money = fn -> Enum.random(["#{Enum.random(12..240)}.#{Enum.random(10..99)}", "#{Enum.random(10..500)}"]) end

    sums =
      for _ <- 1..240 do
        {said, sum} = Enum.random(@calc_said)
        [a, b] = Enum.take_random(20..400, 2) |> Enum.sort()

        values = [
          m: money.(),
          n: to_string(Enum.random(2..9)),
          p: to_string(Enum.random([5, 8, 10, 12, 15, 18, 20, 25, 30])),
          q: to_string(Enum.random([5, 8, 10, 12])),
          a: to_string(a),
          b: to_string(b)
        ]

        row(fill(said, values), [{"sum", fill(sum, values)}])
      end

    nothing = for text <- @calc_none, do: row(text, [{"unknown", true}])
    sums ++ nothing
  end

  ## Written by the large model, and read again by it blind

  @styles [
    "short and casual, some with a typo or two",
    "lowercase, no punctuation, as people type in a hurry",
    "polite, or as commands, with the words in different orders"
  ]
  @focus %{
    "calc" => [
      "splitting a bill or a cost between people, with or without a tip",
      "a percentage of something, or something with a percentage added or taken off",
      "how many or how long, from numbers said in the request",
      "about numbers, that no sum can answer"
    ],
    "jobs" => [
      "once, after a while",
      "once, on a day, a date or at a time",
      "again and again",
      "that don't say when, or say a time that's passed"
    ],
    "curl" => [
      "whether a site is up or fast",
      "what's at an address, its headers, or where it redirects",
      "its https certificate",
      "sending data to an address, or downloading a file",
      "about a site, that fetching it can't answer"
    ]
  }

  defp written("clock", _, _, _), do: []

  defp written(part, kit, ask, say) do
    reads = Reads.drafted(kit)
    shown = Enum.map_join(reads.examples, "\n", fn [i, a] -> "#{i} => #{a}" end)
    brief = "#{reads.instructions}\n\nFor example:\n#{shown}"

    rows =
      for focus <- @focus[part], style <- @styles do
        prompt =
          "#{brief}\n\nWrite 12 different requests someone would type, #{style}: #{focus}. Use made-up names and addresses. For each, the request, then =>, then the JSON the instructions say, one to a line, numbered, and nothing else."

        case ask.(@write, prompt, :write) do
          {:ok, text} ->
            for {_, line} <- Generate.numbered(text),
                [i, a] <- [String.split(line, "=>", parts: 2)],
                {:ok, %{} = json} <- [JSON.decode(String.trim(a))],
                do: %{"input" => String.trim(i), "answer" => line(json), "from" => "written"}

          _ ->
            []
        end
      end
      |> List.flatten()
      |> Enum.uniq_by(&Generate.normal(&1["input"]))

    agreed =
      rows
      |> Enum.chunk_every(10)
      |> Enum.flat_map(fn batch ->
        listed = batch |> Enum.with_index(1) |> Enum.map_join("\n", fn {r, i} -> "#{i}. #{r["input"]}" end)

        prompt =
          "#{listed}\n\nRead each request as the instructions say. Answer with the same numbers, one JSON to a line, as: 1. {...}. Nothing else."

        case ask.(brief, prompt, :check) do
          {:ok, text} ->
            said = Generate.numbered(text)
            for {r, i} <- Enum.with_index(batch, 1), same?(r["answer"], said[i]), do: r

          _ ->
            []
        end
      end)

    say.("  #{length(agreed)} of #{length(rows)} requests the large model wrote read the same again")
    agreed
  end

  defp same?(a, b) when is_binary(b) do
    with {:ok, x} <- JSON.decode(a), {:ok, y} <- JSON.decode(String.trim(b)), do: normal(x) == normal(y), else: (_ -> false)
  end

  defp same?(_, _), do: false

  defp normal(%{} = m), do: Map.new(m, fn {k, v} -> {k, if(k == "text", do: Generate.normal(to_string(v)), else: normal(v))} end)
  defp normal(l) when is_list(l), do: l |> Enum.map(&normal/1) |> Enum.sort()
  defp normal(v) when is_binary(v), do: String.trim_trailing(v, "/")
  defp normal(v), do: v
end
