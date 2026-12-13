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
    reminders: {"how many reminders are open, and due soon", ~w(reminders reminder todo to-do tasks task), "reminders"}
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
      shape(name, got) || unknown(title)
    else
      _ -> unknown(title)
    end
  end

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
    value = Enum.join(Enum.reject(["#{round(level * 100)}%", state, low && "Low Power Mode"], &(&1 in [nil, false])), ", ")
    number("Battery", level, value, level < 0.2)
  end

  defp shape("disk", %{"free" => free, "total" => total}) when is_number(free) and is_number(total) and total > 0,
    do: number("Storage", 1 - free / total, "#{gb(free)} free of #{gb(total)}", free / total < 0.1)

  defp shape("memory", %{"free" => free, "total" => total}) when is_number(free) and is_number(total) and total > 0,
    do: number("Memory", 1 - free / total, "#{gb(free)} free of #{gb(total)}", false)

  defp shape("uptime", %{"seconds" => s}) when is_number(s), do: {:numbers, %{title: "Uptime", value: since(s)}}

  defp shape("network", %{"kind" => kind} = g) when kind in ~w(wifi cellular offline) do
    said = %{"wifi" => "Wi-Fi", "cellular" => "mobile data", "offline" => "offline"}[kind]
    {:status, "Network", if(g["metered"] == true and kind != "offline", do: "#{said}, metered", else: said)}
  end

  defp shape("thermal", %{"state" => state}) when state in ~w(nominal fair serious critical) do
    said = %{"nominal" => "normal", "fair" => "a little warm", "serious" => "hot", "critical" => "too hot"}[state]
    {:status, "Temperature", said}
  end

  defp shape("screen", %{"brightness" => b}) when is_number(b), do: number("Brightness", b, "#{round(b * 100)}%", false)

  defp shape("volume", %{"level" => v} = g) when is_number(v) do
    phones = if g["headphones"] == true, do: ", headphones in", else: ""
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

  defp shape(_, _), do: nil

  defp title(name) do
    %{
      "battery" => "Battery",
      "disk" => "Storage",
      "memory" => "Memory",
      "uptime" => "Uptime",
      "network" => "Network",
      "thermal" => "Temperature",
      "screen" => "Brightness",
      "volume" => "Volume",
      "bluetooth" => "Bluetooth",
      "steps" => "Steps today",
      "walked" => "Walked today",
      "floors" => "Floors today",
      "calendar" => "Events in the next 7 days",
      "reminders" => "Reminders open"
    }[name] || name
  end

  defp number(title, fraction, value, low),
    do: {:numbers, %{title: title, fraction: Float.round(min(max(fraction, 0), 1) * 1.0, 3), value: value, low: low}}

  defp unknown(title), do: {:numbers, %{title: title, value: "–"}}

  defp gb(bytes), do: "#{Float.round(bytes / 1_000_000_000, 1)} GB"

  defp grouped(n),
    do: n |> Integer.to_string() |> String.reverse() |> String.replace(~r/(\d{3})(?=\d)/, "\\1,") |> String.reverse()

  defp since(s) when s < 3600, do: "#{max(round(s / 60), 0)} min"
  defp since(s) when s < 172_800, do: "#{div(round(s), 3600)} h #{rem(div(round(s), 60), 60)} min"
  defp since(s), do: "#{div(round(s), 86_400)} days"
end
