defmodule Whittle.Readings.Phone do
  @moduledoc """
  What can be read on an iPhone. iOS runs no programs, so the app Whittle runs
  in reads the phone and hands over plain numbers: `config :whittle,
  phone_readings: MODULE`, where `MODULE.reading(name)` gives `{:ok, map}` or
  `{:error, why}`. Whittle lays them out, as it does a Mac's.

  Each is read, never changed, and none says what's in anything: how many
  events, not what they are; that the phone is on Wi-Fi, not which network.
  The ones that need the person to allow something say which, in `needs/1`,
  and the app only reads those once they have.
  """

  # name => {what it is, words that mean it, what has to be allowed}
  @all [
    battery: {"charge left, and whether it's charging", ~w(battery juice charge charged charging power plugged plug), nil},
    disk: {"free storage space", ~w(storage space room full free videos photos fit), nil},
    memory: {"memory free for apps", ~w(memory ram), nil},
    uptime: {"time since the phone last restarted", ~w(uptime restart restarted reboot rebooted), nil},
    locale: {"the phone's time zone and language", ~w(timezone zone language locale), nil},
    network: {"Wi-Fi, mobile data or offline", ~w(wifi wi-fi network online offline internet data cellular signal), nil},
    thermal: {"how warm the phone is", ~w(hot warm heat temperature thermal toasty overheating), nil},
    screen: {"screen brightness", ~w(brightness bright dim screen display), nil},
    volume: {"how loud, and whether headphones are in", ~w(volume loud sound mute muted headphones earphones), nil},
    bluetooth: {"whether Bluetooth is on", ~w(bluetooth airpods), "bluetooth"},
    steps: {"steps today", ~w(steps step walked walk), "motion"},
    walked: {"distance walked today", ~w(distance far km kilometres kilometers miles), "motion"},
    floors: {"floors climbed today", ~w(floors stairs climbed), "motion"},
    calendar:
      {"how many events are coming up, and when the next is", ~w(calendar meeting meetings event events busy schedule),
       "calendar"},
    reminders: {"how many reminders are open, and due soon", ~w(reminders reminder todo to-do tasks task), "reminders"},
    sleep: {"how long you slept last night", ~w(sleep slept asleep night rest), "health"},
    heart: {"resting heart rate", ~w(heart pulse bpm resting), "health"},
    energy: {"active energy burned today", ~w(calories kcal energy burned burn), "health"},
    exercise: {"exercise minutes today", ~w(exercise exercised workout minutes), "health"},
    workouts: {"workouts in the last 7 days", ~w(workouts workout trained training gym), "health"},
    photos:
      {"how many photos and videos, and favourites", ~w(photos photo pictures picture videos library favourites favorites),
       "photos"},
    taken: {"photos taken today", ~w(taken today snapped shot), "photos"},
    screenshots: {"how many screenshots", ~w(screenshots screenshot), "photos"},
    activity:
      {"what you're doing now: still, walking, running, cycling or driving",
       ~w(doing driving walking running cycling moving still), "motion"},
    pressure: {"the air pressure", ~w(pressure barometer air), "motion"},
    lights: {"how many lights are on at home", ~w(lights light lamps lamp), "home"},
    indoors: {"the temperatures at home", ~w(thermostat indoors inside house home), "home"},
    locks: {"whether the doors are locked", ~w(lock locks locked door doors unlocked), "home"},
    accessories:
      {"how many home accessories, and how many can't be reached", ~w(accessories devices smart offline unreachable), "home"},
    playing: {"the song playing now", ~w(playing song track listening music), "music"},
    library: {"how many songs are in the music library", ~w(songs library), "music"},
    birthdays: {"how many birthdays are in the next 7 days", ~w(birthday birthdays), "contacts"},
    focus: {"whether a Focus is on", ~w(focus disturb dnd), "focus"}
  ]
  @names Enum.map(@all, fn {name, _} -> to_string(name) end)

  def names, do: @names
  def about, do: Enum.map_join(@all, "\n", fn {name, {about, _, _}} -> "#{name}: #{about}" end)

  @doc "What has to be allowed on the phone to read it, or nil."
  def needs(name), do: Enum.find_value(@all, fn {n, {_, _, needs}} -> if to_string(n) == name, do: needs end)

  @doc "The readings a request mentions by name."
  def mentioned(request) do
    words = Regex.scan(~r/[\w-]+/, String.downcase(request)) |> List.flatten()
    for {name, {_, means, _}} <- @all, Enum.any?(means, &(&1 in words)), do: to_string(name)
  end

  @doc "Reads one, from the app. Something it can't read is shown as unknown, never guessed."
  def read(name, source \\ Application.get_env(:whittle, :phone_readings)) do
    title = title(name)

    with true <- name in @names,
         true <- source != nil,
         {:ok, %{} = got} <- safely(source, name) do
      shape(name, got) |> labelled() || unknown(title)
    else
      _ -> unknown(title)
    end
  end

  # On a phone every reading has a label, so a status reads "Network: Wi-Fi" like the numbers do.
  defp labelled({:status, title, value}), do: {:numbers, %{title: title, value: value}}
  defp labelled(other), do: other

  defp safely(source, name) do
    source.reading(name)
  rescue
    _ -> {:error, :raised}
  catch
    _, _ -> {:error, :raised}
  end

  defp shape("battery", %{"level" => level} = g) when is_number(level) do
    state = %{"charging" => "charging", "full" => "full", "unplugged" => "not charging"}[g["state"]]
    low = g["low_power"] == true

    value =
      Enum.join(
        Enum.reject(["#{round(level * 100)}%", state, if(low, do: "Low Power Mode on", else: "Low Power Mode off")], &is_nil/1),
        ", "
      )

    number("Battery", level, value, level < 0.2)
  end

  defp shape("disk", %{"free" => free, "total" => total}) when is_number(free) and is_number(total) and total > 0,
    do: number("Storage", 1 - free / total, "#{gb(free)} free, of #{gb(total)}", free / total < 0.1)

  defp shape("memory", %{"free" => free, "total" => total}) when is_number(free) and is_number(total) and total > 0,
    do: number("Memory", 1 - free / total, "#{gb(free)} free, of #{gb(total)}", false)

  defp shape("uptime", %{"seconds" => s}) when is_number(s), do: {:numbers, %{title: "Uptime", value: since(s)}}

  defp shape("locale", %{"zone" => zone, "language" => lang}) when is_binary(zone) and is_binary(lang),
    do: {:status, "Time zone and language", "#{zone}, #{lang}"}

  defp shape("network", %{"kind" => kind} = g) when kind in ~w(wifi cellular offline) do
    radio = if is_binary(g["radio"]) and g["radio"] in ~w(5G LTE 3G 2G), do: ", #{g["radio"]}", else: ""
    said = %{"wifi" => "Wi-Fi", "cellular" => "mobile data#{radio}", "offline" => "offline"}[kind]

    metered =
      cond do
        kind == "offline" -> ""
        g["metered"] == true -> ", metered or Low Data Mode"
        true -> ", not metered"
      end

    {:status, "Network", said <> metered}
  end

  defp shape("thermal", %{"state" => state}) when state in ~w(nominal fair serious critical) do
    said = %{"nominal" => "normal", "fair" => "a little warm", "serious" => "hot", "critical" => "too hot"}[state]
    {:status, "Temperature", said}
  end

  defp shape("screen", %{"brightness" => b}) when is_number(b), do: number("Brightness", b, "#{round(b * 100)}%", false)

  defp shape("volume", %{"level" => v} = g) when is_number(v) do
    phones = if g["headphones"] == true, do: ", headphones connected", else: ", no headphones"
    number("Volume", v, "#{round(v * 100)}%#{phones}", false)
  end

  defp shape("bluetooth", %{"on" => on}) when is_boolean(on), do: {:status, "Bluetooth", if(on, do: "on", else: "off")}
  defp shape("steps", %{"steps" => n}) when is_integer(n), do: {:numbers, %{title: "Steps today", value: grouped(n)}}

  defp shape("walked", %{"meters" => m}) when is_number(m),
    do: {:numbers, %{title: "Walked today", value: "#{Float.round(m / 1000, 1)} km"}}

  defp shape("floors", %{"floors" => n}) when is_integer(n), do: {:numbers, %{title: "Floors today", value: "#{n}"}}

  defp shape("calendar", %{"events" => n} = g) when is_integer(n) do
    next = g["next_in_minutes"]
    when_next = if is_integer(next) and next >= 0, do: ", the next in #{since(next * 60)}", else: ""
    {:numbers, %{title: "Events in the next 7 days", value: "#{n}#{when_next}"}}
  end

  defp shape("reminders", %{"open" => open} = g) when is_integer(open) do
    soon = if is_integer(g["due_soon"]), do: ", #{g["due_soon"]} due within a day", else: ""
    {:numbers, %{title: "Reminders open", value: "#{open}#{soon}"}}
  end

  defp shape("sleep", %{"minutes" => m}) when is_integer(m) and m >= 0,
    do: {:numbers, %{title: "Asleep last night", value: since(m * 60)}}

  defp shape("heart", %{"bpm" => n}) when is_integer(n) and n > 0,
    do: {:numbers, %{title: "Resting heart rate", value: "#{n} bpm"}}

  defp shape("energy", %{"kcal" => n}) when is_integer(n) and n >= 0,
    do: {:numbers, %{title: "Active energy today", value: "#{grouped(n)} kcal"}}

  defp shape("exercise", %{"minutes" => n}) when is_integer(n) and n >= 0,
    do: {:numbers, %{title: "Exercise today", value: "#{n} min"}}

  defp shape("workouts", %{"count" => n}) when is_integer(n) and n >= 0,
    do: {:numbers, %{title: "Workouts in the last 7 days", value: "#{n}"}}

  defp shape("photos", %{"photos" => n} = g) when is_integer(n) do
    seen = if g["limited"] == true, do: ", of those you shared with the app", else: ""

    more =
      Enum.reject(
        [g["videos"] && "#{grouped(g["videos"])} videos", g["favourites"] && "#{grouped(g["favourites"])} favourites"],
        &is_nil/1
      )

    {:numbers, %{title: "Photos and videos", value: Enum.join(["#{grouped(n)}" | more], ", ") <> seen}}
  end

  defp shape("taken", %{"today" => n}) when is_integer(n), do: {:numbers, %{title: "Photos taken today", value: "#{n}"}}
  defp shape("screenshots", %{"count" => n}) when is_integer(n), do: {:numbers, %{title: "Screenshots", value: grouped(n)}}

  defp shape("activity", %{"now" => a}) when a in ~w(still walking running cycling driving),
    do: {:status, "Doing now", a}

  defp shape("pressure", %{"kpa" => k}) when is_number(k), do: {:numbers, %{title: "Air pressure", value: "#{round(k * 10)} hPa"}}

  defp shape("lights", %{"on" => on, "total" => total}) when is_integer(on) and is_integer(total),
    do: {:numbers, %{title: "Lights on", value: "#{on} of #{total}"}}

  defp shape("indoors", %{"degrees" => [_ | _] = ds}) do
    if Enum.all?(ds, &is_number/1),
      do: {:numbers, %{title: "Temperatures at home", value: Enum.map_join(ds, ", ", &"#{&1} °C")}}
  end

  defp shape("locks", %{"locked" => l, "total" => t}) when is_integer(l) and is_integer(t) and t > 0,
    do: {:status, "Locks", if(l == t, do: "all #{t} locked", else: "#{t - l} of #{t} unlocked")}

  defp shape("accessories", %{"total" => t, "unreachable" => u}) when is_integer(t) and is_integer(u),
    do: {:numbers, %{title: "Home accessories", value: if(u > 0, do: "#{t}, #{u} not reachable", else: "#{t}, all reachable")}}

  defp shape("playing", %{"playing" => false}), do: {:status, "Playing", "nothing"}

  defp shape("playing", %{"playing" => true, "title" => t} = g) when is_binary(t) and t != "",
    do: {:status, "Playing", if(is_binary(g["artist"]) and g["artist"] != "", do: "#{t}, by #{g["artist"]}", else: t)}

  defp shape("library", %{"songs" => n}) when is_integer(n), do: {:numbers, %{title: "Songs in the library", value: grouped(n)}}

  defp shape("birthdays", %{"count" => n}) when is_integer(n),
    do: {:numbers, %{title: "Birthdays in the next 7 days", value: "#{n}"}}

  defp shape("focus", %{"focused" => f}) when is_boolean(f), do: {:status, "Focus", if(f, do: "on", else: "off")}

  defp shape(_, _), do: nil

  defp title(name) do
    %{
      "battery" => "Battery",
      "disk" => "Storage",
      "memory" => "Memory",
      "uptime" => "Uptime",
      "locale" => "Time zone and language",
      "network" => "Network",
      "thermal" => "Temperature",
      "screen" => "Brightness",
      "volume" => "Volume",
      "bluetooth" => "Bluetooth",
      "steps" => "Steps today",
      "walked" => "Walked today",
      "floors" => "Floors today",
      "calendar" => "Events in the next 7 days",
      "reminders" => "Reminders open",
      "sleep" => "Asleep last night",
      "heart" => "Resting heart rate",
      "energy" => "Active energy today",
      "exercise" => "Exercise today",
      "workouts" => "Workouts in the last 7 days",
      "photos" => "Photos and videos",
      "taken" => "Photos taken today",
      "screenshots" => "Screenshots",
      "activity" => "Doing now",
      "pressure" => "Air pressure",
      "lights" => "Lights on",
      "indoors" => "Temperatures at home",
      "locks" => "Locks",
      "accessories" => "Home accessories",
      "playing" => "Playing",
      "library" => "Songs in the library",
      "birthdays" => "Birthdays in the next 7 days",
      "focus" => "Focus"
    }[name] || name
  end

  defp number(title, fraction, value, low),
    do: {:numbers, %{title: title, fraction: Float.round(min(max(fraction, 0), 1) * 1.0, 3), value: value, low: low}}

  defp unknown(title), do: {:numbers, %{title: title, value: "–"}}

  defp gb(bytes) when bytes >= 10_000_000_000, do: "#{round(bytes / 1_000_000_000)} GB"
  defp gb(bytes), do: "#{Float.round(bytes / 1_000_000_000, 1)} GB"

  defp grouped(n),
    do: n |> Integer.to_string() |> String.reverse() |> String.replace(~r/(\d{3})(?=\d)/, "\\1,") |> String.reverse()

  defp since(s) when s < 3600, do: "#{max(round(s / 60), 0)} min"
  defp since(s) when s < 172_800, do: "#{div(round(s), 3600)} h #{rem(div(round(s), 60), 60)} min"
  defp since(s), do: "#{div(round(s), 86_400)} days"
end
