defmodule Whittle.Preflight do
  @moduledoc """
  What's set up for the small models, which models have been added, and whether
  the Mac is in a fit state for heavy work. Each that isn't ready says what to do
  next. Reads only; starts nothing.
  """
  alias Whittle.{Engine, Lab, Models, Setup, Teacher}

  @min_battery 50
  @min_memory 50

  @doc """
  What runs the models, and the optional pieces some models need. Each has an
  `:id`, and `:next`, what to run if it isn't ready. `:find` finds a program, for tests.
  """
  def parts(opts \\ []) do
    uv = Setup.uv(opts[:find] || (&System.find_executable/1))
    mlx = Setup.mlx?()
    default = Teacher.default()
    running = Whittle.Engine.Served.running()

    large =
      for {name, e} <- Enum.sort(Teacher.all()) do
        marks = [e["kind"], name == default && "the default", Engine.running?(e, running) && "running"]
        "#{name} (#{marks |> Enum.filter(& &1) |> Enum.join(", ")})"
      end

    [
      part(:uv, "uv", uv != nil, uv || missing(:uv, "Not found"), "whittle setup"),
      part(:mlx, "MLX", mlx, if(mlx, do: "Installed", else: missing(:mlx, "Not installed")), "whittle setup"),
      base(:tiny),
      base(:medium),
      models(),
      %{
        part(
          :large,
          "Large models",
          large != [],
          if(large == [], do: "None set", else: Enum.join(large, ", ")),
          "whittle large add NAME mlx MODEL"
        )
        | optional: true
      }
    ] ++ [loaded(), serving(), specialists(), orchestrator(), decider(), memory(), stats(), mcp_web()] ++ labs() ++ readers()
  end

  # Whether agents using whittle mcp may fetch web pages. Off until the person turns it on.
  defp mcp_web do
    {detail, next} =
      if Whittle.MCP.web?(),
        do: {"On: agents using whittle mcp can fetch public pages", "whittle mcp web off, to stop it"},
        else: {"Off. Turn it on with: whittle mcp web on", nil}

    %{part(:mcp_web, "Web pages for MCP agents", true, detail, next) | optional: true}
  end

  # opencode and pi, once attached, reach the large models through it. A quick look, on this Mac only.
  defp serving do
    ok = Whittle.Service.serving?()
    detail = if ok, do: "At #{Whittle.Attach.url()}", else: "Not running. It starts on its own when an agent needs it"
    %{part(:serving, "whittle serve", ok, detail, nil) | optional: true}
  end

  # Whether a small model may answer /v1 requests first. Off until the person turns it on.
  defp specialists do
    {detail, next} =
      if Whittle.Service.Specialists.on?(),
        do:
          {"On: Whittle decides first, and a small model answers short requests it's sure of, once checked",
           "whittle serve specialists off, to stop it"},
        else: {"Off. Every /v1 request goes to the large model. Turn it on with: whittle serve specialists on", nil}

    %{part(:serve_specialists, "Small models first in whittle serve", true, detail, next) | optional: true}
  end

  # Whether the medium model looks into what Whittle isn't sure of. Off until the person turns it on.
  defp orchestrator do
    adapter = if Whittle.Orchestrator.Server.adapter?(), do: ", with its adapter", else: ""

    {taught?, taught, teach} = Whittle.Orchestrator.Teach.state()

    {detail, next} =
      if Whittle.Orchestrator.on?(),
        do:
          {"On#{adapter}: when Whittle isn't sure, the medium model asks several specialists, then answers or hands the large model what they found",
           "whittle orchestrator off, to stop it"},
        else: {"Off. Whittle picks one model for each request. Turn it on with: whittle orchestrator on", nil}

    identify =
      if Whittle.Identify.on?(),
        do: ". Each part of a request is identified first, and the specialists that only look are asked before it",
        else: ""

    %{
      part(:orchestrator, "Orchestrator", taught?, "#{detail}. Its adapter: #{taught}#{identify}", teach || next)
      | optional: true
    }
  end

  # The model servers loaded now, by any Whittle of yours, and how long each stays unused.
  defp loaded do
    names = for {name, e} <- Engine.started(), into: %{}, do: {e["port"], name}

    detail =
      case Engine.kept() do
        [] ->
          "None"

        kept ->
          Enum.map_join(kept, ", ", fn k ->
            stays = if k.left, do: "#{div(k.left + 59, 60)} more", else: "#{div(k.idle, 60)}"
            "#{names[k.port] || "port #{k.port}"} (stays #{stays} unused minutes)"
          end)
      end

    %{part(:loaded, "Loaded now", true, detail <> ". Stop them with: whittle engine stop", nil) | optional: true}
  end

  # Without its embedding model, the shared memory is searched by words only.
  defp memory do
    {ok, detail} =
      if Setup.downloaded?("memory"),
        do: {true, "Searched by meaning and words"},
        else: {false, missing(:memory, "Words only. The embedding model isn't downloaded")}

    %{part(:memory, "Memory's meaning search", ok, detail, "whittle setup memory") | optional: true}
  end

  # What `whittle stats` keeps: whether it's on, how big it is, and how many requests.
  defp stats do
    s = Whittle.Stats.settings()

    kept =
      case Whittle.Stats.Query.size() do
        %{bytes: 0} -> "nothing kept yet"
        %{bytes: b, requests: n} -> "#{n} requests, #{Float.round(b / 1_048_576, 1)} MB, kept #{s.days} days"
      end

    {detail, next} =
      if s.on,
        do: {"On: #{kept}", "whittle stats off, to stop it"},
        else: {"Off: #{kept}. Turn it on with: whittle stats on", nil}

    %{part(:stats, "Stats (whittle stats)", true, detail, next) | optional: true}
  rescue
    e ->
      %{
        part(:stats, "Stats (whittle stats)", false, "Can't be read: #{Exception.message(e)}", "whittle stats forget")
        | optional: true
      }
  end

  # What decides which helper a request is for, when the rules don't.
  defp decider do
    {ok, detail, next} = Whittle.Decider.state()
    %{part(:decider, "Decider", ok, detail, next) | optional: true}
  end

  # Whittle has none of its own, so until some are added there's nothing to run.
  defp models do
    case {length(Models.all()), length(Setup.missing())} do
      {0, _} -> part(:models, "Models", false, "None added. Whittle has none of its own", "whittle setup")
      {n, 0} -> part(:models, "Models", true, "#{n} added", nil)
      {n, missing} -> part(:models, "Models", true, "#{n} added, #{missing} of the starter set not", nil)
    end
  end

  # Each model with a tiny model that reads requests, and whether it's been taught to.
  defp readers do
    for m <- Models.all(), Whittle.Reads.drafted(m) do
      name = "#{m["name"]}'s reader"
      on = Whittle.Reads.of(m) != nil

      %{
        case Whittle.Reads.Adapter.said(m) do
          nil -> part(:reader, name, on, if(on, do: "On, untrained", else: "Kept off, untrained"), "whittle train #{m["name"]}")
          said -> part(:reader, name, on, String.capitalize(said), if(on, do: nil, else: "whittle train #{m["name"]} --write"))
        end
        | optional: true
      }
    end
  end

  # Each model with a lab, which tries what it writes. Until it can run, that goes unchecked.
  defp labs do
    for m <- Models.all(), m["lab"] do
      name = "#{m["name"]}'s lab"

      %{
        case Lab.status(m) do
          {:ok, _} -> part(:lab, name, true, "Ready", nil)
          {:needs, need} -> part(:lab, name, false, "Needs #{need}", Lab.install(need) <> Lab.then_setup(m))
          :uninstalled -> part(:lab, name, false, "What it uses isn't installed", "whittle setup #{m["name"]}")
          :changed -> part(:lab, name, false, "Changed since you added it", "whittle add #{m["name"]}")
          _ -> part(:lab, name, false, "Missing", "whittle add #{m["name"]}")
        end
        | optional: true
      }
    end
  end

  # A size another engine runs needs nothing downloaded.
  defp base(id) do
    size = Atom.to_string(id)
    engine = Engine.all()[size]

    detail =
      cond do
        engine -> "Runs on #{engine["kind"]}"
        Setup.downloaded?(size) -> "Downloaded"
        true -> missing(id, "Not downloaded")
      end

    part(id, "#{String.capitalize(size)} model", engine != nil or Setup.downloaded?(size), detail, "whittle setup #{size}")
  end

  defp missing(id, said), do: "#{said}, #{Setup.size(id)}"

  defp part(id, name, ok, detail, next), do: %{id: id, name: name, ok: ok, detail: detail, next: next, optional: false}

  @doc "One line for each, and what to do next for any that isn't ready, unless `next: false`."
  def shown(rows, opts \\ []) do
    Enum.map_join(rows, "\n", fn r ->
      "  #{if r.ok, do: "Ready  ", else: "Not yet"}  #{r.name}: #{r.detail}" <>
        if(r.ok or r.next == nil or opts[:next] == false, do: "", else: "\n           Next: #{r.next}")
    end)
  end

  # What a command printed, or nothing when it can't be run, so a missing one
  # is a check that isn't ready rather than a crash.
  defp said(cmd, args) do
    {out, _} = System.cmd(cmd, args, stderr_to_stdout: true)
    out
  rescue
    ErlangError -> ""
  end

  @doc """
  Whether training may run on battery, for this run: `--on-battery`, or yes to
  the TUI's question. It still needs the charge `checks/0` asks, and stops
  below 30%, as plugged in.
  """
  def on_battery?, do: Application.get_env(:whittle, :on_battery, false)

  def on_battery(on?), do: Application.put_env(:whittle, :on_battery, on?)

  @doc "Whether all that keeps heavy work from starting is that the Mac is unplugged."
  def only_unplugged?(failed), do: failed != [] and Enum.all?(failed, &(&1.name == "Plugged in"))

  @doc "What to say when heavy work doesn't start: what's wrong, and how to go on battery when that's all."
  def not_started(failed) do
    "Not started. " <>
      Enum.map_join(failed, " ", &"#{&1.name}: #{String.downcase(&1.detail)}.") <>
      if(only_unplugged?(failed), do: " To do it on battery anyway, add --on-battery.", else: "")
  end

  def checks do
    batt = said("pmset", ["-g", "batt"])
    mem = said("memory_pressure", ["-Q"])
    running = said("/bin/ps", ["-axo", "rss=,comm="])

    plugged = batt =~ "AC Power"
    battery = percent(~r/(\d+)%/, batt)
    memory = percent(~r/free percentage: (\d+)%/, mem)

    [
      check(
        "Plugged in",
        plugged or on_battery?(),
        cond do
          plugged -> "On mains power"
          on_battery?() -> "Running on battery, which you allowed for this"
          true -> "Running on battery"
        end,
        "Plug the Mac in, or add --on-battery"
      ),
      # No battery reading means a desktop Mac, which is fine.
      check(
        "Battery above #{@min_battery}%",
        battery == nil or battery >= @min_battery,
        show(battery, "charged"),
        "Charge it to #{@min_battery}%"
      ),
      # No memory reading is not fine: we can't tell, so don't train.
      check("Enough free memory", memory != nil and memory >= @min_memory, show(memory, "free"), "Quit apps you aren't using"),
      check(
        "No other large model running",
        large(running) == nil,
        if(name = large(running), do: "#{name} may be one", else: "None found"),
        "Stop #{large(running)}"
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
      not (batt =~ "AC Power") and not on_battery?() -> "the Mac is unplugged"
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

  defp check(name, ok, detail, next), do: %{name: name, ok: ok, detail: detail, next: next}

  defp percent(regex, text) do
    case Regex.run(regex, text) do
      [_, n] -> String.to_integer(n)
      nil -> nil
    end
  end

  defp show(nil, _), do: "Couldn't tell"
  defp show(n, what), do: "#{n}% #{what}"
end
