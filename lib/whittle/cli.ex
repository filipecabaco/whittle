defmodule Whittle.CLI do
  @moduledoc """
  The `whittle` command. Each goes to the area it belongs to, such as `Whittle.CLI.Models`,
  and the short ones are answered here.
  """
  import Whittle.CLI.Terminal
  alias Whittle.CLI
  alias Whittle.CLI.{Answer, Help, Large, Retro, Sites, Teach}
  alias Whittle.{ACP, Cleaner, Decider, Look, Models, Repos, Skills, Stats}

  # The commands that answer requests, and so note them in `Whittle.Stats`.
  @answering ~w(run acp mcp serve)

  def main(argv) do
    {argv, battery} = {argv -- ["--on-battery"], "--on-battery" in argv}
    Whittle.Preflight.on_battery(battery)
    Logger.configure(level: :warning)
    Whittle.Interrupt.install()
    for app <- [:req, :bandit], do: {:ok, _} = Application.ensure_all_started(app)
    if pwd = System.get_env("PWD"), do: File.cd(pwd)
    # So a Whittle that keeps running, as `whittle acp` does, can tell a newer one was installed.
    Whittle.Installed.note()
    # Only what answers notes requests; teaching and scoring ask models too (see `Whittle.Stats`).
    unless List.first(argv) in @answering, do: Stats.quiet()

    # A large model that's on hold for want of room says so, whatever's asked for it.
    on_hold = Whittle.Progress.held_only(&IO.puts(:stderr, &1))

    case Whittle.Progress.with(on_hold, fn -> run(argv) end) do
      :ok -> Stats.flush(2_000)
      {:ok, message} -> tap(IO.puts(message), fn _ -> Stats.flush(2_000) end)
      {:error, why} -> fail(why)
    end
  end

  @doc """
  Runs a command as `main/1` does, for an app that runs Whittle in its own VM
  (the iPhone's): what it prints goes to the caller's group leader, and it
  returns `:ok`, `{:ok, message}` or `{:error, why}` instead of halting.
  """
  def call(argv) do
    unless List.first(argv) in @answering, do: Stats.quiet()
    result = run(argv)
    Stats.flush(2_000)
    result
  end

  defp fail(why) do
    IO.puts(:stderr, why)
    Stats.flush(2_000)
    System.halt(1)
  end

  # On its own, in a terminal that can draw, it's the TUI; from a script, a pipe or CI, the help, as ever.
  defp run([]), do: if(Whittle.TUI.refused() == nil, do: run(["tui"]), else: run(["help"]))
  defp run([help]) when help in ["help", "--help", "-h"], do: Help.run(["help"])
  defp run(["help" | _] = argv), do: Help.run(argv)

  # Each area's commands, by their first word.
  defp run(["run" | _] = argv), do: Answer.run(argv)

  defp run([word | _] = argv) when word in ~w(list show add remove search update verify make models publish share),
    do: CLI.Models.run(argv)

  defp run([word | _] = argv) when word in ~w(practice review test train rules), do: Teach.run(argv)
  defp run([word | _] = argv) when word in ~w(engine large stop websearch serve), do: Large.run(argv)
  defp run([word | _] = argv) when word in ~w(connect disconnect connector), do: Sites.run(argv)
  defp run([word | _] = argv) when word in ~w(setup check), do: CLI.Setup.run(argv)
  defp run(["retro" | _] = argv), do: Retro.run(argv)
  defp run(["orchestrator" | _] = argv), do: CLI.Orchestrator.run(argv)
  defp run(["stats" | _] = argv), do: CLI.Stats.run(argv)

  defp run(["settings"]), do: {:ok, Whittle.Settings.said()}
  defp run(["settings", "--json"]), do: {:ok, JSON.encode!(Whittle.Settings.all())}
  defp run(["settings", "--rows", "--json"]), do: json(Whittle.App.settings())
  defp run(["memory", "--json"]), do: with({:ok, found} <- Whittle.App.memory(""), do: json(found))

  defp run(["memory", "search", "--json" | words]),
    do: with({:ok, found} <- Whittle.App.memory(Enum.join(words, " ")), do: json(found))

  # The commands that change a setting, under settings too: whittle settings engine idle 30.
  defp run(["settings", setting | rest]) when setting in ~w(auto engine large websearch folders decider orchestrator),
    do: run([setting | rest])

  defp run(["settings", "idle" | rest]), do: run(["engine", "idle" | rest])
  defp run(["settings", "serve", "specialists" | rest]), do: run(["serve", "specialists" | rest])
  defp run(["settings", "stats", word | rest]) when word in ~w(on off keep), do: run(["stats", word | rest])
  defp run(["settings" | _]), do: {:error, "Try: whittle settings, or whittle settings --json"}
  defp run([version]) when version in ["version", "--version"], do: IO.puts(Application.spec(:whittle, :vsn))

  defp run(["tui"]), do: Whittle.TUI.run()
  defp run(["chat"]), do: Whittle.TUI.run(screen: :chat)

  defp run(["secret" | rest]), do: Whittle.Secrets.Command.run(rest, if(terminal?(), do: &yes?/1))

  defp run(["acp"]), do: ACP.serve()
  # The MCP servers ACP sessions get.
  defp run(["servers" | rest]), do: Whittle.MCPServers.Command.run(rest, if(terminal?(), do: &agree?/1))

  defp run(["mcp"]), do: Whittle.MCP.serve()
  # These were switches once. Both tools are always offered now.
  defp run(["mcp", w | _]) when w in ["web", "search"],
    do: {:ok, "Agents using whittle mcp can always search the web and fetch pages, with web_search and web_fetch."}

  defp run(["mcp" | _]), do: {:error, "Try: whittle mcp, or whittle attach mcp to see how to add it to an agent"}

  defp run(["attach", "mcp"]), do: {:ok, Whittle.MCP.attach(System.find_executable("whittle") || "whittle")}

  defp run(["attach", harness | rest]) when harness in ["opencode", "pi"] do
    case OptionParser.parse(rest, strict: [yes: :boolean, remove: :boolean]) do
      {opts, [], []} ->
        ask = if terminal?(), do: &yes?/1
        Whittle.Attach.run(harness, opts ++ [ask: ask, program: System.find_executable("whittle") || "whittle"])

      _ ->
        {:error, "Try: whittle attach #{harness}, with --yes to agree without being asked, or --remove to undo it"}
    end
  end

  defp run(["attach", app]) when app in ["raycast", "assistant", "whittle-assistant"], do: {:ok, Whittle.Attach.raycast()}

  defp run(["attach" | _]),
    do: {:error, "Try: whittle attach opencode, whittle attach pi, whittle attach mcp, or whittle attach raycast"}

  # Widgets are Whittle Assistant's.
  defp run(["widget" | _]),
    do: {:error, "Widgets are made by Whittle Assistant now: whittle-assistant widget help. To get it: whittle attach raycast"}

  defp run(["memory"]), do: run(["memory", "recent"])

  defp run(["memory", "recent" | effort]) when length(effort) <= 1,
    do:
      with(
        {:ok, found} <- Whittle.Memory.recent(effort: List.first(effort), limit: 20),
        do: {:ok, Whittle.MCP.Memory.listed(found)}
      )

  defp run(["memory", "search" | rest]) do
    case OptionParser.parse(rest, strict: [effort: :string, kind: :string, limit: :integer]) do
      {opts, [_ | _] = words, []} ->
        with {:ok, found, meaning} <- Whittle.Memory.search(Enum.join(words, " "), opts) do
          if not meaning, do: IO.puts(:stderr, "Searched by words only, as the medium model isn't set up.")
          {:ok, Whittle.MCP.Memory.listed(found)}
        end

      _ ->
        {:error, "Try: whittle memory search WORDS"}
    end
  end

  defp run(["memory", "forget" | ids]) when ids != [] do
    Enum.reduce_while(ids, {:ok, "Forgotten."}, fn id, ok ->
      case Whittle.Memory.forget(id) do
        :ok -> {:cont, ok}
        error -> {:halt, error}
      end
    end)
  end

  defp run(["memory" | _]), do: {:error, "Try: whittle memory, whittle memory recent EFFORT, search WORDS or forget ID"}

  defp run(["clean" | flags]) when flags in [[], ["--json"]] do
    text = IO.read(:stdio, :eof)
    result = Cleaner.clean(if(is_binary(text), do: text, else: ""))

    if flags == ["--json"] do
      {:ok, JSON.encode!(result)}
    else
      hidden = Enum.map_join(result.hidden, ", ", fn {kind, n} -> "#{n} #{String.downcase(kind)}" end)
      IO.puts(:stderr, "Hidden: #{if hidden == "", do: "nothing", else: hidden}. #{result.warning} Check it before you share it.")
      {:ok, result.text}
    end
  end

  # launchd runs this, at the time that was asked for.
  defp run(["job", "run", id]), do: Whittle.Jobs.run(id)
  defp run(["jobs" | rest]), do: Whittle.Jobs.Command.run(rest, if(terminal?(), do: &yes?/1))

  defp run(["projects" | rest]), do: Whittle.Projects.Command.run(rest)

  defp run(["skills"]), do: {:ok, Skills.list()}
  defp run(["skill", "add", name]), do: Skills.add(name)
  defp run(["skill", "remove", name]), do: Skills.remove(name)
  defp run(["decider" | _]), do: {:error, Decider.removed()}

  defp run(["auto"]), do: {:ok, Whittle.Auto.said()}
  defp run(["auto", on_off]) when on_off in ["on", "off"], do: Whittle.Auto.set(on_off == "on")
  defp run(["auto" | _]), do: {:error, "Try: whittle auto, whittle auto on or whittle auto off"}

  defp run(["eval" | rest]), do: Whittle.Eval.command(rest)

  # The last request asked from this terminal, unless a number (or an app's ref) says which.
  defp run([said | rest]) when said in ["good", "bad"] do
    {request, note} =
      case rest do
        [id | more] -> if id =~ ~r/\A(#?\d+|[0-9a-f]{8})\z/, do: {id, Enum.join(more, " ")}, else: {nil, Enum.join(rest, " ")}
        [] -> {nil, nil}
      end

    Stats.feedback(request, said == "good", note)
  end

  defp run(["folders"]), do: {:ok, Enum.join(Repos.folders(), "\n")}

  defp run(["folders", folder]) do
    Repos.add(folder)
    {:ok, "Whittle will look for Git repositories in #{Path.expand(folder)}."}
  end

  defp run(["guide"]) do
    [_, _, guide] = Path.join(Models.priv(), "skills/whittle-model/SKILL.md") |> File.read!() |> String.split("---\n", parts: 3)

    {:ok,
     "#{String.trim(guide)}\n\n## Looks\n\nThe ways things can look. For one's rules to design by: whittle guide look NAME\n\n#{Look.list()}"}
  end

  defp run(["guide", "look"]), do: {:ok, Look.list()}

  defp run(["guide", "look", name]) do
    if name in Look.names(),
      do: {:ok, Look.rules(name)},
      else: {:error, "There's no look called #{name}. There's: #{Enum.join(Look.names(), ", ")}."}
  end

  defp run([word | _]), do: unknown(word)

  @doc false
  # What an area says of a command it has, asked in a way it doesn't.
  def unknown(word), do: {:error, "There's no command called #{word}. Try: whittle help all"}

  @doc false
  # What a command returns, without printing it or stopping, for tests and whittle tui.
  def command(argv), do: run(argv)
end
