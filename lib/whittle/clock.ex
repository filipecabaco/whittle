defmodule Whittle.Clock do
  @moduledoc """
  Times around the world, from the Mac's own `date`. The request's words say
  which places and what time; nothing is looked up online.
  """
  alias Whittle.Models

  @date "/bin/date"
  # Every place the Mac knows, as "new york" => "America/New_York".
  @cities "/usr/share/zoneinfo/zone.tab"
          |> File.read!()
          |> String.split("\n")
          |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
          |> Map.new(fn line ->
            zone = line |> String.split("\t") |> Enum.at(2)
            {zone |> String.split("/") |> List.last() |> String.downcase() |> String.replace(~r/[_-]/, " "), zone}
          end)
          # Places that are also everyday words.
          |> Map.drop(~w(center troll easter currie))

  @others %{
    "America/Los_Angeles" => [
      "sf",
      "san francisco",
      # With "the", as Tampa and Green Bay have one too.
      "the bay area",
      "sf bay area",
      "san francisco bay area",
      "la",
      "seattle",
      "california",
      "silicon valley",
      "portland",
      "san diego",
      "las vegas",
      "pacific time",
      "pt",
      "pst",
      "pdt",
      "west coast"
    ],
    "America/New_York" => [
      "nyc",
      "boston",
      "washington",
      "washington dc",
      "miami",
      "atlanta",
      "philadelphia",
      "eastern time",
      "et",
      "est",
      "edt",
      "east coast",
      "usa"
    ],
    "America/Chicago" => ["texas", "austin", "houston", "dallas", "central time", "cst", "cdt"],
    "America/Denver" => ["colorado", "salt lake city", "mountain time", "mst", "mdt"],
    "America/Toronto" => ["montreal", "ottawa"],
    "America/Sao_Paulo" => ["brazil", "rio", "rio de janeiro", "brasilia"],
    "America/Mexico_City" => ["mexico"],
    "America/Argentina/Buenos_Aires" => ["argentina"],
    "America/Bogota" => ["colombia"],
    "America/Santiago" => ["chile"],
    "Europe/Lisbon" => ["portugal", "porto"],
    "Europe/London" => ["uk", "england", "scotland", "edinburgh", "manchester", "britain", "bst"],
    "Europe/Dublin" => ["ireland"],
    "Europe/Paris" => ["france", "cet", "cest"],
    "Europe/Berlin" => ["germany", "munich", "hamburg", "frankfurt"],
    "Europe/Madrid" => ["spain", "barcelona"],
    "Europe/Rome" => ["italy", "milan"],
    "Europe/Amsterdam" => ["netherlands", "holland"],
    "Europe/Zurich" => ["switzerland", "geneva"],
    "Europe/Warsaw" => ["poland", "krakow"],
    "Europe/Kyiv" => ["ukraine", "kiev"],
    "Europe/Athens" => ["greece"],
    "Europe/Stockholm" => ["sweden"],
    "Europe/Copenhagen" => ["denmark"],
    "Europe/Oslo" => ["norway"],
    "Europe/Helsinki" => ["finland"],
    "Europe/Istanbul" => ["turkey"],
    "Europe/Moscow" => ["russia"],
    "Asia/Tokyo" => ["japan", "osaka", "jst"],
    "Asia/Seoul" => ["korea", "south korea"],
    "Asia/Shanghai" => ["china", "beijing", "shenzhen"],
    "Asia/Kolkata" => ["india", "delhi", "new delhi", "mumbai", "bangalore", "bengaluru", "chennai", "hyderabad", "ist"],
    "Asia/Dubai" => ["uae", "abu dhabi"],
    "Asia/Jerusalem" => ["israel", "tel aviv"],
    "Asia/Ho_Chi_Minh" => ["vietnam", "hanoi", "saigon"],
    "Asia/Jakarta" => ["indonesia"],
    "Asia/Manila" => ["philippines"],
    "Asia/Bangkok" => ["thailand"],
    "Asia/Singapore" => ["sgt"],
    "Australia/Sydney" => ["australia", "canberra"],
    "Pacific/Auckland" => ["new zealand", "wellington"],
    "Africa/Johannesburg" => ["south africa", "cape town"],
    "Africa/Cairo" => ["egypt"],
    "Africa/Nairobi" => ["kenya"],
    "Africa/Lagos" => ["nigeria"],
    "Etc/UTC" => ["utc", "gmt", "zulu"]
  }
  @zones for({zone, names} <- @others, name <- names, into: @cities, do: {name, zone})
  @shouted ~w(la et pt est ist)
  @words Map.keys(@zones) |> Enum.sort_by(&(-String.length(&1))) |> Enum.map_join("|", &Regex.escape/1)
  # Made once, as they are long.
  @places Regex.compile!("(?<![\\w./-])(#{@words})(?![\\w/-]|\\.\\w)", "i")
  @time Regex.compile!(
          "(?:at |by )?\\b(noon|midnight|(?:[01]?\\d|2[0-3]):[0-5]\\d(?:\\s?[ap]m)?|(?:1[0-2]|0?[1-9])\\s?[ap]m)\\b",
          "i"
        )
  @days ~w(monday tuesday wednesday thursday friday saturday sunday)

  ## What's asked

  @doc "Every place the words know, by name, such as \"new york\" => \"America/New_York\"."
  def known, do: @zones

  @doc "The places in a request, as `{name, zone}`, in order."
  def places(request) do
    @places
    |> Regex.scan(request, capture: :first)
    |> List.flatten()
    # "LA" is a place, and "la" is usually not.
    |> Enum.reject(&(String.downcase(&1) in @shouted and &1 != String.upcase(&1)))
    |> Enum.map(&{title(&1), @zones[String.downcase(&1)]})
    |> Enum.uniq_by(&elem(&1, 0))
  end

  defp title(name) do
    cond do
      String.length(name) <= 3 -> String.upcase(name)
      String.downcase(name) == "sf bay area" -> "SF Bay Area"
      true -> name |> String.replace(~r/\Athe /i, "") |> String.split() |> Enum.map_join(" ", &String.capitalize/1)
    end
  end

  @doc "Whether a request says a time of day, such as 3pm or 15:00."
  def time?(request), do: time(request) != nil

  @doc "The job that's plainly meant, or nil."
  def hint(request) do
    cond do
      request =~ ~r/\b(stop (tracking|following|showing)|untrack|forget)\b/i -> "forget"
      request =~ ~r/\b(track|follow|add|save|keep)\b/i and places(request) != [] -> "save"
      request =~ ~r/\b(overlap|meet|meeting|working hours|office hours|good time|best time)\b/i and time(request) == nil -> "meet"
      time(request) -> "convert"
      request =~ ~r/\b(difference|ahead|behind|hours? between|how far)\b/i -> "difference"
      places(request) != [] -> "now"
      request =~ ~r/\b(time ?zones?|world clock|my (places|clocks|times)|times? (everywhere|around))\b/i -> "places"
      true -> nil
    end
  end

  @doc "The time of day a request says, as HH:MM, or nil."
  def said_time(request) do
    with {_, {h, m}} <- time(request), do: :io_lib.format("~2..0B:~2..0B", [h, m]) |> to_string()
  end

  # An hour and minute, such as 3pm or 15:00.
  defp time(request) do
    case Regex.run(@time, request) do
      [_, said] -> {said, clock(String.downcase(said))}
      nil -> nil
    end
  end

  defp clock("noon"), do: {12, 0}
  defp clock("midnight"), do: {0, 0}

  defp clock(text) do
    [_, h, m, half] = Regex.run(~r/\A(\d+)(?::(\d+))?\s?([ap]m)?\z/, text) |> Kernel.++(["", ""]) |> Enum.take(4)
    h = String.to_integer(h)
    h = if half != "", do: rem(h, 12) + if(half == "pm", do: 12, else: 0), else: h
    {h, if(m == "", do: 0, else: String.to_integer(m))}
  end

  ## Doing it

  @doc """
  What will be done, as `{:ok, data}`, `{:ask, data, shown}` or `{:error, why}`, or
  `{:unsure, why}` when the words name somewhere the clock doesn't know, which a
  model may read: see `planned/4`.
  """
  def plan(command, request, _target, run) do
    places = places(request)

    case {command, places} do
      # Somewhere it doesn't know, as well as or instead of those it does.
      {c, _} when c != "places" and is_binary(c) ->
        if somewhere?(Regex.replace(@places, request, " ")), do: {:unsure, unknown()}, else: plan_known(c, places, request, run)

      _ ->
        plan_known(command, places, request, run)
    end
  end

  @doc "What the words alone say, as they did before a model could read what they don't know."
  def by_words(command, request, run), do: plan_known(command, places(request), request, run)

  defp plan_known(command, places, request, run) do
    case {command, places} do
      # With nowhere named, now is the time here.
      {c, []} when c in ["now", "meet"] ->
        plan_with(command, [], request, run)

      {c, []} when c in ["save", "forget", "difference"] ->
        {:unsure, "Say where, such as Tokyo or New York."}

      {"convert", _} ->
        if time(request), do: {:ok, converting(places, request)}, else: {:unsure, "Say what time, such as 3pm in Tokyo."}

      _ ->
        plan_with(command, places, request, run)
    end
  end

  defp unknown, do: "Whittle doesn't know that place. Say a city, such as Tokyo or New York."

  defp plan_with(command, places, request, run) do
    case command do
      "places" ->
        if saved() == [], do: {:error, "No places yet. Try: keep track of the time in Tokyo"}, else: {:ok, %{places: saved()}}

      "save" ->
        {:ask, %{places: places}, "Keep track of the time in #{names(places)}."}

      "forget" ->
        {:ask, %{places: places}, "Stop keeping track of the time in #{names(places)}."}

      "meet" ->
        if length(all = together(places, run)) > 1,
          do: {:ok, %{places: all}},
          else: {:error, "Say where the others are, such as Tokyo or New York."}

      "convert" ->
        {:ok, converting(places, request)}

      _ ->
        {:ok, %{places: places, request: request}}
    end
  end

  # Words that name a place, once the time's taken out, such as "in the bay area".
  defp somewhere?(request) do
    rest = Regex.replace(@time, request, " ")
    filler = ~w(here my our local this now me you it all a any and or what which when how is that their there time times
                moment rn pls please yet today tonight tomorrow right currently atm then exactly the)

    rest
    |> String.downcase()
    |> then(&Regex.scan(~r/\b(?:in|at|for|from)\s+(?:the\s+)?([\p{L}]{3,})/u, &1, capture: :all_but_first))
    |> List.flatten()
    |> Enum.any?(&(&1 not in filler))
  end

  ## What a model read

  @doc "What the model's given to read: the request as it is."
  def reading(request), do: request

  @doc """
  The plan for what a model read a request as, checked as strictly as the words
  are: `{"places": [ZONE]}`, or `{"from": ZONE, "to": [ZONE], "at": "HH:MM"}` to
  convert a time, where a zone is an IANA name this Mac has, or "here". Each
  zone must be one the request names, as the Mac's own list knows it: see
  `grounded?/2`. Anything else, or a zone it doesn't have, is turned down with
  `{:error, why}`.
  """
  def planned(command, said, request, run) do
    case {command, said} do
      {c, %{"from" => from, "at" => at} = said} when c in ["now", "convert"] ->
        with {:ok, hm} <- hour_minute(at),
             {:ok, from} <- one_zone(from),
             {:ok, to} <- zones(List.wrap(said["to"] || [])),
             [] <- Map.keys(said) -- ["from", "to", "at"],
             # The time the request says, and places it names.
             ^at <- said_time(request),
             true <- Enum.all?([from | to], &named?(&1, request)),
             # Somewhere to itself is nothing asked.
             true <- from not in to and to != [] do
          to = Enum.reject(to, &(&1 == :here))
          {:ok, %{from: from, to: to -- [from], at: hm, request: request}}
        else
          _ -> {:error, unknown()}
        end

      {_, %{"places" => list} = said} when is_list(list) and map_size(said) == 1 ->
        with {:ok, places} <- zones(list), true <- Enum.all?(places, &named?(&1, request)) do
          places = places |> Enum.reject(&(&1 == :here)) |> Enum.uniq()

          cond do
            places == [] and command in ["save", "forget", "difference"] -> {:error, "Say where, such as Tokyo or New York."}
            places == [] and command == "now" -> {:error, unknown()}
            command == "convert" -> {:error, "Say what time, such as 3pm in Tokyo."}
            true -> plan_with(command, places, request, run)
          end
        else
          _ -> {:error, unknown()}
        end

      _ ->
        {:error, unknown()}
    end
  end

  # Every word a zone goes by on this Mac: its city, its country, and what its list says of it,
  # such as Hawaii for Pacific/Honolulu, and the words Whittle knows for it.
  @generic ~w(most areas area of the and west east north south central eastern western northern southern mountain pacific
              atlantic time zone island islands river coast border except see) |> MapSet.new()
  @countries "/usr/share/zoneinfo/iso3166.tab"
             |> File.read!()
             |> String.split("\n")
             |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
             |> Map.new(&(&1 |> String.split("\t") |> List.to_tuple()))
  @grounds "/usr/share/zoneinfo/zone.tab"
           |> File.read!()
           |> String.split("\n")
           |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
           |> Enum.map(&String.split(&1, "\t"))
           |> Enum.reduce(%{}, fn [code, _, zone | comment], acc ->
             said =
               comment
               |> Enum.join(" ")
               |> String.split(~r/\s+-\s+|[,;\/()]|\bexcept\b/)
               |> Kernel.++([@countries[code] || ""])
               |> Enum.map(&(&1 |> String.downcase() |> String.replace(~r/[^a-z ]/, " ") |> String.split() |> Enum.join(" ")))
               |> Enum.reject(&(&1 == "" or String.length(&1) < 4 or MapSet.member?(@generic, &1)))

             Map.update(acc, zone, said, &(&1 ++ said))
           end)
  @aliases Enum.group_by(@zones, &elem(&1, 1), &elem(&1, 0))

  @doc """
  Whether `request` names `zone`: its city, its country, or a region the Mac's
  zone list gives it, as said or misspelt a little. So a model that knows a
  place only by a name the request doesn't say, or swaps two places, is turned
  down rather than trusted.
  """
  def grounded?(zone, request) do
    words = Regex.scan(~r/[a-z]+/, String.downcase(request)) |> List.flatten()
    city = zone |> String.split("/") |> List.last() |> String.downcase() |> String.replace("_", " ")
    names = Enum.uniq([city | @grounds[zone] || []] ++ (@aliases[zone] || []))

    Enum.any?(names, fn name ->
      n = length(String.split(name))
      said = words |> Enum.chunk_every(n, 1, :discard) |> Enum.map(&Enum.join(&1, " "))
      Enum.any?(said, &(&1 == name or edits(&1, name) <= slack(name)))
    end)
  end

  # A letter or two wrong, by how long the name is: none for four letters or fewer.
  defp slack(name), do: if(String.length(name) <= 4, do: 0, else: if(String.length(name) <= 10, do: 1, else: 2))

  @doc false
  def edits(a, b) do
    {a, b} = {String.to_charlist(a), String.to_charlist(b)}

    b
    |> Enum.reduce(Enum.to_list(0..length(a)), fn cb, [first | _] = prev ->
      {row, _} =
        a
        |> Enum.zip(Enum.zip(prev, tl(prev)))
        |> Enum.reduce({[first + 1], first}, fn {ca, {diag, up}}, {[left | _] = acc, _} ->
          {[Enum.min([left + 1, up + 1, diag + if(ca == cb, do: 0, else: 1)]) | acc], up}
        end)

      Enum.reverse(row)
    end)
    |> List.last()
  end

  defp named?(:here, request), do: request =~ ~r/\b(here|my|me|i|local|mine)\b/i
  defp named?({_, zone}, request), do: grounded?(zone, request)

  defp zones(list) do
    Enum.reduce_while(list, {:ok, []}, fn z, {:ok, acc} ->
      case one_zone(z) do
        {:ok, place} -> {:cont, {:ok, acc ++ [place]}}
        error -> {:halt, error}
      end
    end)
  end

  defp one_zone("here"), do: {:ok, :here}

  defp one_zone(zone) when is_binary(zone) do
    if zone?(zone),
      do: {:ok, {zone_name(zone), zone}},
      else: {:error, "#{String.slice(zone, 0, 60)} isn't a time zone this Mac has."}
  end

  defp one_zone(_), do: {:error, "That isn't a time zone."}

  @regions ~w(Africa America Antarctica Arctic Asia Atlantic Australia Europe Indian Pacific Etc)
  @tab @cities |> Map.values() |> MapSet.new() |> MapSet.put("Etc/UTC")

  @doc "Whether `zone` is an IANA time zone this Mac has, such as Europe/Helsinki."
  def zone?(zone) when is_binary(zone) do
    zone =~ ~r/\A(#{Enum.join(@regions, "|")})(\/[A-Za-z][A-Za-z0-9_+-]{0,30}){1,2}\z/ and
      (zone in @tab or File.regular?(Path.join("/usr/share/zoneinfo", zone)))
  end

  def zone?(_), do: false

  # America/Los_Angeles is Los Angeles.
  defp zone_name(zone), do: zone |> String.split("/") |> List.last() |> String.replace("_", " ")

  defp hour_minute(at) when is_binary(at) do
    case Regex.run(~r/\A([01]?\d|2[0-3]):([0-5]\d)\z/, at) do
      [_, h, m] -> {:ok, {String.to_integer(h), String.to_integer(m)}}
      _ -> :error
    end
  end

  defp hour_minute(_), do: :error

  def go(command, data, run) do
    now = now(run)

    case command do
      "now" ->
        places = here_last(data.places, run)
        {:ok, Enum.join([times(places, now, run) | apart(places, now, run)], "\n")}

      "places" ->
        {:ok, times(here_last(data.places, run), now, run)}

      "convert" ->
        convert(data, now, run)

      "difference" ->
        {:ok,
         Enum.map_join(data.places, "\n", fn place -> difference(pair(data.places, place, run), now, run) end)
         |> String.split("\n")
         |> Enum.uniq()
         |> Enum.reject(&(&1 == ""))
         |> Enum.join("\n")}

      "meet" ->
        meet(data.places, now, run)

      "save" ->
        keep(Enum.uniq_by(saved() ++ data.places, &elem(&1, 0)), "Keeping track of #{names(data.places)}.")

      "forget" ->
        keep(Enum.reject(saved(), &(&1 in data.places)), "No longer keeping track of #{names(data.places)}.")
    end
  end

  @doc """
  The places whose time now an answer gives, `[%{name, zone}]`, so an app can
  keep each going rather than show when it asked. `[]` for any other answer,
  such as a time that was converted.
  """
  def live(command, data, run) when command in ["now", "places"],
    do: for({name, zone} <- here_last(data.places, run), is_binary(zone), do: %{name: name, zone: zone})

  def live(_, _, _), do: []

  defp names(places), do: Enum.map_join(places, " and ", &elem(&1, 0))

  # Your own time comes too, to compare.
  defp here_last(places, run) do
    {_, zone} = here = here(run)
    if Enum.any?(places, &(elem(&1, 1) == zone)), do: places, else: places ++ [here]
  end

  defp together(places, run),
    do: if(places == [], do: here_last(saved(), run), else: here_last(places, run)) |> Enum.uniq_by(&elem(&1, 1))

  defp here(run) do
    {out, _} = run.("/usr/bin/readlink", ["/etc/localtime"])

    case String.split(out, "zoneinfo/") do
      [_, zone] -> {"Here", String.trim(zone)}
      _ -> {"Here", nil}
    end
  end

  defp times(places, at, run),
    do: Enum.map_join(places, "\n", fn {name, zone} -> "#{name}\t#{date(zone, at, "+%H:%M, %a %-d %b", run)}" end)

  # "3pm in Tokyo" is their time. "3pm in Tokyo, from Lisbon" or "3pm here" isn't.
  defp converting(places, request) do
    {said, hm} = time(request)
    [_, later] = String.split(request, said, parts: 2)

    from =
      cond do
        later =~ ~r/\A,?\s*(here|my time|local|our time)\b/i -> :here
        m = List.first(places(later |> String.split(~r/\b(to|for)\b|,|\b(?<=\w )in (?=.+ in )/i) |> hd())) -> m
        places != [] and later =~ ~r/\A\W*(to|for)\b/i -> :here
        places != [] -> hd(places)
        true -> :here
      end

    %{from: from, to: places -- [from], at: hm, request: request}
  end

  defp convert(%{from: from, to: to, at: {h, m}, request: request}, now, run) do
    here = here(run)
    from = if from == :here, do: here, else: from
    to = to ++ if(from == here, do: [], else: [here])
    to = if to == [], do: saved(), else: to

    with [_ | _] <- to, {:ok, at} <- moment(from, day(request, from, now, run), {h, m}, run) do
      {:ok, Enum.join([times([from | to], at, run) | apart([from | to], at, run)], "\n")}
    else
      [] -> {:error, "Say where, such as: 3pm here in Tokyo."}
      error -> error
    end
  end

  defp day(request, {_, zone}, now, run) do
    today = Date.from_iso8601!(date(zone, now, "+%Y-%m-%d", run))
    name = Enum.find(@days, &(String.downcase(request) =~ &1))

    cond do
      request =~ ~r/\btomorrow\b/i -> Date.add(today, 1)
      request =~ ~r/\byesterday\b/i -> Date.add(today, -1)
      name -> Date.add(today, Integer.mod(Enum.find_index(@days, &(&1 == name)) + 1 - Date.day_of_week(today), 7))
      true -> today
    end
  end

  defp moment({_, zone}, day, {h, m}, run) do
    text = "#{day} #{pad(h)}:#{pad(m)}:00"

    case run.({@date, [{"TZ", zone}]}, ["-j", "-f", "%Y-%m-%d %H:%M:%S", text, "+%s"]) do
      {out, 0} -> {:ok, out |> String.trim() |> String.to_integer()}
      _ -> {:error, "The Mac couldn't work that out."}
    end
  end

  # How far each place named is from here, worked out from their offsets at that moment, so
  # half-hour zones and summer time are right, and whether it's another day there.
  defp apart(places, at, run) do
    case here(run) do
      {_, nil} ->
        []

      {_, here} ->
        mine = offset(here, at, run)
        today = date(here, at, "+%Y-%m-%d", run)

        for {name, zone} <- Enum.uniq_by(places, &elem(&1, 1)), name != "Here", zone != here do
          minutes = offset(zone, at, run) - mine
          day = date(zone, at, "+%Y-%m-%d", run)

          gap =
            cond do
              minutes > 0 -> "#{name} is #{long(minutes)} ahead of here"
              minutes < 0 -> "#{name} is #{long(-minutes)} behind here"
              true -> "#{name} has the same time as here"
            end

          other =
            cond do
              day > today -> ", and it's #{date(zone, at, "+%A", run)} there already"
              day < today -> ", and it's still #{date(zone, at, "+%A", run)} there"
              true -> ""
            end

          "Difference\t#{gap}#{other}"
        end
    end
  rescue
    # A Mac's date says the offsets; where it can't, the times are still right without it.
    MatchError -> []
  end

  # Between two that are named, or one that's named and here.
  defp pair([a, b | _], _, _), do: {a, b}
  defp pair([a], _, run), do: {a, here(run)}

  defp difference({{a, za}, {b, zb}}, now, run) do
    minutes = offset(za, now, run) - offset(zb, now, run)
    b = if b == "Here", do: "here", else: b

    cond do
      minutes == 0 -> "#{a}\tThe same time as #{b}"
      minutes > 0 -> "#{a}\t#{long(minutes)} ahead of #{b}"
      true -> "#{a}\t#{long(-minutes)} behind #{b}"
    end
  end

  defp long(minutes) do
    h = div(minutes, 60)
    hours = if h > 0, do: "#{h} #{if h == 1, do: "hour", else: "hours"}"
    rest = if rem(minutes, 60) > 0, do: "#{rem(minutes, 60)} minutes"
    [hours, rest] |> Enum.reject(&is_nil/1) |> Enum.join(" ")
  end

  # When it's between 9 and 6 for everyone, on the next day that's worked.
  defp meet(places, now, run) do
    {_, zone} = List.last(places)
    today = Date.from_iso8601!(date(zone, now, "+%Y-%m-%d", run))
    day = Enum.find(0..3, &(Date.day_of_week(Date.add(today, &1)) <= 5)) |> then(&Date.add(today, &1))

    with {:ok, start} <- moment({"", zone}, day, {0, 0}, run) do
      offsets = Map.new(places, fn {_, z} -> {z, offset(z, start + 12 * 3600, run)} end)
      minute = fn at, z -> Integer.mod(div(at, 60) + offsets[z], 1440) end

      ok? = fn at, from, to ->
        Enum.all?(places, fn {_, z} -> minute.(at, z) >= from * 60 and minute.(at, z) + 30 <= to * 60 end)
      end

      slots = for i <- 0..47, do: start + i * 1800
      range = fn z, list -> "#{hm(minute.(hd(list), z))} to #{hm(minute.(List.last(list), z) + 30)}" end

      case {run_of(Enum.filter(slots, &ok?.(&1, 9, 18))), run_of(Enum.filter(slots, &ok?.(&1, 7, 22)))} do
        {[_ | _] = good, _} ->
          {:ok, Enum.map_join(places, "\n", fn {name, z} -> "#{name}\t#{range.(z, good)}" end)}

        {[], [_ | _] = late} ->
          {:ok,
           "Working hours\tNever all at once. Between 7:00 and 22:00:\n" <>
             Enum.map_join(places, "\n", fn {name, z} -> "#{name}\t#{range.(z, late)}" end)}

        _ ->
          {:ok, "Working hours\tThere's no time that's between 7:00 and 22:00 for everyone"}
      end
    end
  end

  # The longest stretch without a break.
  defp run_of(slots) do
    slots
    |> Enum.chunk_while(
      [],
      fn s, acc -> if acc == [] or s - hd(acc) == 1800, do: {:cont, [s | acc]}, else: {:cont, Enum.reverse(acc), [s]} end,
      &{:cont, Enum.reverse(&1), []}
    )
    |> Enum.max_by(&length/1, fn -> [] end)
  end

  defp hm(minutes), do: "#{div(minutes, 60)}:#{pad(rem(minutes, 60))}"
  defp pad(n), do: n |> to_string() |> String.pad_leading(2, "0")

  defp now(run), do: run.(@date, ["+%s"]) |> elem(0) |> String.trim() |> String.to_integer()
  defp date(nil, at, format, run), do: run.(@date, ["-r", "#{at}", format]) |> elem(0) |> String.trim()
  defp date(zone, at, format, run), do: run.({@date, [{"TZ", zone}]}, ["-r", "#{at}", format]) |> elem(0) |> String.trim()

  defp offset(zone, at, run) do
    [_, sign, h, m] = Regex.run(~r/([+-])(\d\d)(\d\d)/, date(zone, at, "+%z", run))
    n = String.to_integer(h) * 60 + String.to_integer(m)
    if sign == "-", do: -n, else: n
  end

  ## Places kept

  defp saved, do: for([n, z] <- Models.read_json(file(), []), do: {n, z})

  defp keep(places, said) do
    Models.write_json(file(), Enum.map(places, &Tuple.to_list/1))
    {:ok, said}
  end

  defp file, do: Path.join(Models.home(), "places.json")
end
