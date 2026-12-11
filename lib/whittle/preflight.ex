defmodule Whittle.Preflight do
  @moduledoc "Checks that the Mac is in a fit state to train. Reads only; starts nothing."

  @min_battery 50
  @min_memory 50

  def checks do
    {batt, _} = System.cmd("pmset", ["-g", "batt"])
    {mem, _} = System.cmd("memory_pressure", ["-Q"])
    {running, _} = System.cmd("/bin/ps", ["-axo", "rss=,comm="])

    plugged = batt =~ "AC Power"
    battery = percent(~r/(\d+)%/, batt)
    memory = percent(~r/free percentage: (\d+)%/, mem)

    [
      check("Plugged in", plugged, if(plugged, do: "On mains power", else: "Running on battery")),
      # No battery reading means a desktop Mac, which is fine.
      check("Battery above #{@min_battery}%", battery == nil or battery >= @min_battery, show(battery, "charged")),
      # No memory reading is not fine: we can't tell, so don't train.
      check("Enough free memory", memory != nil and memory >= @min_memory, show(memory, "free")),
      check(
        "No other large model running",
        large(running) == nil,
        if(name = large(running), do: "#{name} may be one", else: "None found")
      )
    ]
  end

  @doc "Why a running job should stop, or nil. Looser than `checks/0`: a model is loaded by now."
  def unsafe do
    {batt, _} = System.cmd("pmset", ["-g", "batt"])
    {mem, _} = System.cmd("memory_pressure", ["-Q"])
    {swap, _} = System.cmd("sysctl", ["-n", "vm.swapusage"])
    battery = percent(~r/(\d+)%/, batt)
    memory = percent(~r/free percentage: (\d+)%/, mem)
    swapped = percent(~r/used = (\d+)/, swap)

    cond do
      not (batt =~ "AC Power") -> "the Mac is unplugged"
      battery != nil and battery < 30 -> "the battery is at #{battery}%"
      memory == nil or memory < 6 -> "memory is nearly full"
      swapped != nil and swapped > 4000 -> "the Mac is swapping heavily"
      true -> nil
    end
  end

  # What usually runs one, if it's using real memory, or anything that uses as much as one does.
  @runners ~r/llama|ollama|mlx|vllm|lm.?studio|koboldcpp/i

  @doc "The name of something that may be running a large model, from `ps`, or nil."
  def large(running), do: running |> heavy() |> List.first()

  defp heavy(running) do
    for line <- String.split(running, "\n", trim: true),
        [kb, path] <- [String.split(String.trim(line), ~r/\s+/, parts: 2)],
        gb = String.to_integer(kb) / 1_048_576,
        name = Path.basename(path),
        gb > 8 or (gb > 1 and name =~ @runners),
        do: name
  end

  defp check(name, ok, detail), do: %{name: name, ok: ok, detail: detail}

  defp percent(regex, text) do
    case Regex.run(regex, text) do
      [_, n] -> String.to_integer(n)
      nil -> nil
    end
  end

  defp show(nil, _), do: "Couldn't tell"
  defp show(n, what), do: "#{n}% #{what}"
end
