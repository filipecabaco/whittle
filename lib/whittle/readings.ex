defmodule Whittle.Readings do
  @moduledoc """
  What can be read from this Mac for a model with `"read"`. This list is the
  guardrail: a model names things from it, and nothing it writes is ever run.

  Each is read with fixed commands. None changes anything, or uses the network.
  """

  # name => {what it is, words that mean it}
  @all [
    battery: {"charge left", ~w(battery juice charge charged power plugged)},
    cpu: {"how busy the processor is", ~w(cpu processor load busy)},
    memory: {"RAM in use", ~w(memory ram)},
    swap: {"swap in use", ~w(swap swapping)},
    disk: {"free storage space", ~w(disk storage space room drive ssd)},
    uptime: {"time since the last restart", ~w(uptime restart restarted reboot rebooted)},
    apps: {"programs using the most processor", ~w(apps programs processes hogging eating slow)},
    services: {"local development servers and ports", ~w(service services server servers port ports localhost)},
    containers: {"Docker containers", ~w(docker container containers)},
    music: {"the song playing now", ~w(music song track playing playlist listening spotify tune)},
    volume: {"how loud the sound is", ~w(volume loud loudness sound audio mute muted)},
    speakers: {"the speakers or headphones in use", ~w(speaker speakers headphone headphones)},
    devices: {"battery of connected Bluetooth devices", ~w(bluetooth device devices mouse keyboard trackpad airpods earbuds)},
    vpn: {"whether each VPN is on", ~w(vpn vpns tailscale proton twingate)},
    folders: {"caches and developer files using space", ~w(cache caches clutter)},
    security: {"whether the Mac's protections are on", ~w(security secure firewall encryption filevault protected)},
    timer: {"a countdown", ~w(timer minute minutes countdown pomodoro)}
  ]
  @names Enum.map(@all, fn {name, _} -> to_string(name) end)
  @folders ["~/.cache", "~/Library/Caches", "~/Library/Developer"]
  # Into one side first, and one at a time. A lock left by a crash is ignored after ten minutes.
  @measure ~S[out=$1; shift; find "$out.lock" -maxdepth 0 -mmin +10 -exec rmdir {} \; 2>/dev/null; mkdir "$out.lock" 2>/dev/null || exit; nice du -sk "${@/#\~/$HOME}" >"$out.new" 2>/dev/null; mv "$out.new" "$out"; rmdir "$out.lock"]
  @quiet ~w(rapportd ControlCenter ControlCe sharingd identityservicesd)

  # What "how is my Mac?" shows.
  @health ~w(battery cpu memory disk)

  @doc "What can be read on this device."
  def names, do: if(Whittle.Device.phone?(), do: Whittle.Readings.Phone.names(), else: @names)

  @doc "What can be read on any device, as a model may name for one Whittle isn't on."
  def everywhere, do: Enum.uniq(@names ++ Whittle.Readings.Phone.names())

  def about do
    if Whittle.Device.phone?(),
      do: Whittle.Readings.Phone.about(),
      else: Enum.map_join(@all, "\n", fn {name, {about, _}} -> "#{name}: #{about}" end)
  end

  @doc "The readings a request mentions by name."
  def mentioned(request) do
    if Whittle.Device.phone?(), do: Whittle.Readings.Phone.mentioned(request), else: mac_mentioned(request)
  end

  defp mac_mentioned(request) do
    words = Regex.scan(~r/\w+/, String.downcase(request)) |> List.flatten()
    said = for {name, {_, means}} <- @all, Enum.any?(means, &(&1 in words)), do: to_string(name)

    cond do
      request =~ ~r/\b(using|taking|eating|hogging|filling)\b.*\b(space|disk|storage|room)\b/i -> ["folders"]
      Enum.any?(~w(health healthy checkup feeling feel), &(&1 in words)) -> Enum.uniq(@health ++ said)
      true -> said
    end
  end

  @doc """
  `read` given each name, in order. Some take a while, so they're read side by
  side. What goes wrong in one goes wrong here, as if read in turn.
  """
  def each(names, read) do
    names
    |> Task.async_stream(
      fn name ->
        try do
          {:ok, read.(name)}
        catch
          kind, reason -> {:raised, kind, reason, __STACKTRACE__}
        end
      end,
      timeout: :infinity,
      max_concurrency: max(length(names), 1)
    )
    |> Enum.map(fn
      {:ok, {:ok, reading}} -> reading
      {:ok, {:raised, kind, reason, stack}} -> :erlang.raise(kind, reason, stack)
    end)
  end

  @doc """
  Reads one thing: `{:numbers, item}`, `{:list, items}` or `{:status, title, subtitle}`.
  On an iPhone it's read by the app Whittle runs in: see `Whittle.Readings.Phone`.
  """
  def read(name, opts \\ [], run \\ &run/2) do
    if Whittle.Device.phone?(), do: Whittle.Readings.Phone.read(name), else: mac(name, opts, run)
  end

  defp mac("battery", _, run) do
    text = run.("/usr/bin/pmset", ["-g", "batt"])

    case Regex.run(~r/(\d+)%/, text) do
      [_, n] ->
        n = String.to_integer(n)
        number("Battery", n / 100, low: n < 20 and not (text =~ "AC Power"))

      nil ->
        unknown("Battery")
    end
  end

  defp mac("cpu", _, run) do
    with [_, load] <- Regex.run(~r/([\d.]+)/, run.("/usr/sbin/sysctl", ["-n", "vm.loadavg"])),
         {cores, _} <- Integer.parse(run.("/usr/sbin/sysctl", ["-n", "hw.ncpu"])) do
      busy = min(1.0, elem(Float.parse(load), 0) / cores)
      number("CPU", busy, low: busy > 0.9)
    else
      _ -> unknown("CPU")
    end
  end

  defp mac("memory", _, run) do
    case Regex.run(~r/free percentage: (\d+)%/, run.("/usr/bin/memory_pressure", ["-Q"])) do
      [_, free] -> number("Memory", 1 - String.to_integer(free) / 100, low: String.to_integer(free) < 10)
      nil -> unknown("Memory")
    end
  end

  defp mac("swap", _, run) do
    case Regex.run(~r/total = ([\d.]+)M\s+used = ([\d.]+)M/, run.("/usr/sbin/sysctl", ["-n", "vm.swapusage"])) do
      [_, total, used] ->
        {total, used} = {elem(Float.parse(total), 0), elem(Float.parse(used), 0)}
        fraction = if total > 0, do: used / total, else: 0.0
        number("Swap", fraction, value: "#{Float.round(used / 1024, 1)} GB", low: used > 4000)

      nil ->
        unknown("Swap")
    end
  end

  defp mac("disk", _, run) do
    with [_, line | _] <- String.split(run.("/bin/df", ["-k", "/System/Volumes/Data"]), "\n"),
         [_, total, _, free | _] <- String.split(line),
         {total, ""} when total > 0 <- Integer.parse(total),
         {free, ""} <- Integer.parse(free) do
      number("Disk", 1 - free / total, value: "#{div(free, 1_048_576)} GB free", low: free / total < 0.1)
    else
      _ -> unknown("Disk")
    end
  end

  defp mac("uptime", opts, run) do
    case Regex.run(~r/sec = (\d+)/, run.("/usr/sbin/sysctl", ["-n", "kern.boottime"])) do
      [_, booted] ->
        hours = div((opts[:now] || System.os_time(:second)) - String.to_integer(booted), 3600)
        {:numbers, %{title: "Since restart", value: if(hours < 48, do: "#{hours} h", else: "#{div(hours, 24)} days")}}

      nil ->
        unknown("Since restart")
    end
  end

  defp mac("apps", _, run) do
    items =
      for line <- String.split(run.("/bin/ps", ["-Aceo", "pcpu=,comm=", "-r"]), "\n", trim: true),
          [cpu, name] <- [String.split(String.trim(line), " ", parts: 2)],
          {cpu, _} <- [Float.parse(cpu)],
          cpu >= 1,
          do: %{title: String.trim(name), value: "#{round(cpu)}%", low: cpu > 90}

    {:list, Enum.take(items, 6)}
  end

  # With ports, says whether each is up. Without, lists what's listening.
  defp mac("services", opts, run) do
    open = run.("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fcn"]) |> listening()

    case opts[:ports] do
      ports when ports in [nil, []] ->
        {:list, for({port, name} <- Enum.sort(open), port >= 1024, name not in @quiet, do: %{title: name, value: ":#{port}"})}

      ports ->
        {:list,
         for(p <- ports, do: %{title: open[p] || "Port #{p}", value: if(open[p], do: ":#{p} up", else: "down"), low: !open[p]})}
    end
  end

  # The sockets are named so a Docker set to use another machine isn't asked.
  defp mac("containers", _, run) do
    [Path.expand("~/.orbstack/run/docker.sock"), "/var/run/docker.sock"]
    |> Enum.find_value(fn socket ->
      out = run.("/usr/local/bin/docker", ["--host", "unix://" <> socket, "ps", "--format", "{{.Names}}\t{{.Status}}"])
      rows = out |> String.split("\n", trim: true) |> Enum.map(&String.split(&1, "\t"))
      if out != "" and Enum.all?(rows, &match?([_, _], &1)), do: rows
    end)
    |> case do
      nil -> {:list, []}
      rows -> {:list, for([name, status] <- rows, do: %{title: name, value: status, low: status =~ "unhealthy"})}
    end
  end

  # Some screens and headphones set their own volume, and the Mac can't tell.
  defp mac("volume", _, run) do
    text = run.("/usr/bin/osascript", ["-e", "get volume settings"])

    case Regex.run(~r/output volume:(\d+)/, text) do
      [_, n] -> number("Volume", String.to_integer(n) / 100, value: if(text =~ "output muted:true", do: "Muted"))
      nil -> unknown("Volume")
    end
  end

  defp mac("speakers", _, run) do
    with {:ok, %{"SPAudioDataType" => groups}} <- JSON.decode(run.("/usr/sbin/system_profiler", ["SPAudioDataType", "-json"])),
         devices = Enum.flat_map(groups, &(&1["_items"] || [])),
         %{"_name" => name} <- Enum.find(devices, &(&1["coreaudio_default_audio_output_device"] == "spaudio_yes")) do
      {:numbers, %{title: "Speakers", value: name}}
    else
      _ -> unknown("Speakers")
    end
  end

  # Asking whether an app is running doesn't start it.
  defp mac("music", _, run) do
    Enum.find_value(["Spotify", "Music"], {:status, "Nothing playing", nil}, fn app ->
      script = """
      if application "#{app}" is running then
        tell application "#{app}"
          if player state is playing then return (name of current track) & linefeed & (artist of current track)
        end tell
      end if
      """

      case String.split(run.("/usr/bin/osascript", ["-e", script]), "\n", trim: true) do
        [track, artist] -> {:status, track, artist}
        _ -> nil
      end
    end)
  end

  # Only connected ones: the Mac also remembers old readings from the rest.
  defp mac("devices", _, run) do
    with {:ok, %{"SPBluetoothDataType" => groups}} <-
           JSON.decode(run.("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"])) do
      {:list,
       for group <- groups, device <- group["device_connected"] || [], {name, about} <- device do
         levels =
           for part <- ~w(Main Left Right), {n, _} <- [Integer.parse(about["device_batteryLevel#{part}"] || "")], do: n

         if levels == [],
           do: %{title: name, value: "connected"},
           else: %{title: name, value: "#{Enum.min(levels)}%", low: Enum.min(levels) < 20}
       end}
    else
      _ -> {:list, []}
    end
  end

  # Addresses and serial numbers are left out of these.
  defp mac("paired", _, run),
    do: {:list, for({name, _, on} <- paired(run), do: %{title: name, value: if(on, do: "connected", else: "not connected")})}

  defp mac("signal", _, run) do
    {:list,
     for {name, about, true} <- paired(run) do
       signal = if about["device_rssi"], do: "signal #{about["device_rssi"]} dBm"
       firmware = if about["device_firmwareVersion"], do: "firmware #{about["device_firmwareVersion"]}"
       kind = about["device_minorType"]
       %{title: name, value: [kind, signal, firmware] |> Enum.reject(&is_nil/1) |> Enum.join(", ")}
     end}
  end

  defp mac("bluetooth", _, run) do
    case run.("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"]) do
      "" ->
        unknown("Bluetooth")

      text ->
        {:numbers, %{title: "Bluetooth", value: if(text =~ ~r/"controller_state"\s*:\s*"attrib_on"/, do: "on", else: "off")}}
    end
  end

  defp mac("vpn", _, run) do
    {:list,
     for [_, state, name] <-
           Regex.scan(
             ~r/\((Connected|Connecting|Disconnected|Disconnecting)\).*"(.+?)"/,
             run.("/usr/sbin/scutil", ["--nc", "list"])
           ) do
       %{title: name, value: if(state == "Connected", do: "on", else: if(state == "Connecting", do: "connecting", else: "off"))}
     end}
  end

  defp mac("security", _, run) do
    checks = [
      {"Disk encryption", "/usr/bin/fdesetup", ["status"], ~r/FileVault is (On|Off)/},
      {"Firewall", "/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], ~r/Firewall is (enabled|disabled)/},
      {"System protection", "/usr/bin/csrutil", ["status"], ~r/status: (enabled|disabled)/},
      {"App checking", "/usr/sbin/spctl", ["--status"], ~r/assessments (enabled|disabled)/}
    ]

    {:list,
     for {title, program, args, pattern} <- checks do
       case Regex.run(pattern, run.(program, args)) do
         [_, state] ->
           %{title: title, value: if(state in ["On", "enabled"], do: "on", else: "OFF"), low: state in ["Off", "disabled"]}

         nil ->
           %{title: title, value: "–"}
       end
     end}
  end

  # Adding up folders takes a while, so it's done in the background every hour.
  defp mac("folders", _, run) do
    file = Path.join(Whittle.Models.home(), "folders.txt")

    if age(file) > 3600,
      do: run.("/usr/bin/perl", ["-e", Whittle.Actions.detach(), "/bin/bash", "-c", @measure, "measure", file | @folders])

    case File.read(file) do
      {:ok, text} ->
        {:list,
         for line <- String.split(text, "\n", trim: true),
             [size, folder] <- [String.split(line, "\t")],
             {kb, ""} <- [Integer.parse(size)] do
           {kb, %{title: String.replace(folder, Path.expand("~"), "~"), value: "#{Float.round(kb / 1_048_576, 1)} GB"}}
         end
         |> Enum.sort_by(&(-elem(&1, 0)))
         |> Enum.map(&elem(&1, 1))}

      _ ->
        {:list, [%{title: "Measuring, for about a minute", value: ""}]}
    end
  end

  defp age(file) do
    case File.stat(file, time: :posix) do
      {:ok, %{mtime: at}} -> System.os_time(:second) - at
      _ -> :never
    end
  end

  defp paired(run) do
    case JSON.decode(run.("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"])) do
      {:ok, %{"SPBluetoothDataType" => groups}} ->
        for group <- groups,
            key <- ["device_connected", "device_not_connected"],
            device <- group[key] || [],
            {name, about} <- device,
            do: {name, about, key == "device_connected"}

      _ ->
        []
    end
  end

  defp listening(text) do
    text
    |> String.split("\n", trim: true)
    |> Enum.reduce({nil, %{}}, fn
      "c" <> name, {_, found} -> {String.replace(name, "\\x20", " "), found}
      "n" <> address, {name, found} -> {name, put_port(found, Regex.run(~r/:(\d+)$/, address), name)}
      _, acc -> acc
    end)
    |> elem(1)
  end

  defp put_port(found, [_, port], name), do: Map.put_new(found, String.to_integer(port), name)
  defp put_port(found, nil, _), do: found

  defp number(title, fraction, opts) do
    {:numbers,
     %{
       title: title,
       fraction: Float.round(fraction * 1.0, 3),
       value: opts[:value] || "#{round(fraction * 100)}%",
       low: opts[:low] || false
     }}
  end

  defp unknown(title), do: {:numbers, %{title: title, value: "–"}}

  defp run(program, args) do
    case System.cmd(program, args, stderr_to_stdout: true) do
      {out, 0} -> out
      _ -> ""
    end
  rescue
    _ -> ""
  end
end
