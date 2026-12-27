defmodule Whittle.CLI do
  @moduledoc "The `whittle` command."
  alias Whittle.Large.{Effort, Fit}

  alias Whittle.{
    ACP,
    Capabilities,
    Chain,
    Cleaner,
    Connect,
    Coordinator,
    Decide,
    Decider,
    Decider.Rules,
    Harness,
    Jq,
    Kit,
    Long,
    Look,
    Maker,
    Missed,
    Models,
    Orchestrator,
    Practice,
    Preflight,
    Repos,
    Router,
    Runner,
    Scan,
    Screen,
    Service,
    Setup,
    Share,
    Shell,
    Skills,
    Stats,
    Teacher,
    Worker
  }

  @settled [:command, :target, :repo, :count]
  @efforts Whittle.Large.Effort.scale()

  # The commands that answer requests, and so note them in `Whittle.Stats`.
  @answering ~w(run acp mcp serve)

  # What retro's own words are for, so a model named like one isn't mistaken for it.
  @retro %{
    "teach" => "whittle retro teach NAME 1 2",
    "new" => ~s(whittle retro new NAME 1 2 --about "what it's for"),
    "forget" => "whittle retro forget 1 2",
    "undo" => "whittle retro undo NAME",
    "clear" => "whittle retro clear"
  }

  @intro """
  Whittle is a harness for local AI. Its agents are models of every size, tiny to large,
  each tuned on this Mac for its own job. It has none of its own: whittle setup offers a
  starter set, and whittle add adds any other.
  """

  @help """
  #{@intro}
    whittle                       open the TUI: a chat first, then your models, what Whittle did and missed, settings and jobs
    whittle run "REQUEST"         ask (--model NAME, --file FILE, --json; whittle help run for more)
    whittle chat                  chat in this folder, with your earlier chats beside it
    whittle setup                 download what's missing, and add the starter models
    whittle check                 what's ready, and what to do next
    whittle add NAME              add a model (search WORDS finds one, remove NAME drops it)
    whittle connect SITE          sign in to a site (disconnect SITE signs out)
    whittle attach APP            use Whittle from opencode, pi, Raycast or an MCP app
    whittle make "WHAT IT'S FOR"  have the large model build a small one
    whittle settings              every setting, what it is now and how to change it
    whittle stop                  unload every model now (whittle settings idle MINUTES: when on their own)
    whittle help all              everything else (whittle help COMMAND for one)
  """

  @help_all """
  #{@intro}
  Everyday
    whittle                       in a terminal, the TUI (whittle tui); from a script, this help
    whittle chat                  chat in this folder, in the terminal, with your earlier chats beside it. A small
                                  model answers if one does that, else the large model, which can use the folder
                                  and asks before it changes anything (Esc goes to your chats, ? for the keys)
    whittle run "REQUEST"         answer a request, or run a command with a model you've added
                                  Start it with /large, or /large:NAME, for a large model: whittle run "/large hello"
        --model NAME              use this small model
        --file FILE               what the request is about. JSON goes to the jq model (--file - reads it from stdin)
                                  A PDF or a picture is read by macOS: whittle run "copy the text" --file scan.pdf
        --why                     say which model would take it, and why, without running it. With the orchestrator
                                  on, what it looked into, step by step (it only looks)
        --effort LEVEL            how much the large model thinks first, if it takes it: none, low, medium, high
                                  or xhigh. Without it, the orchestrator may choose, else the model's default
        --yes                     run a command that changes something without asking first
        --command NAME            which of the model's commands (and --target, --repo, --count N for what on)
        --json                    for other programs
        --raw                     print what the model gave as it came, such as the JSON curl got, to pipe on:
                                  whittle run "get URL" --raw | whittle run "the stars" --file -
    whittle setup                 start here: says what's missing and sets it up, asking before each download,
                                  and recommends a starter set of models, from the shared index, which you can change
        --yes                     agree to everything but a lab, for scripts and editors
                                  (or --uv, --tiny, --medium, --memory, --models, --no-medium)
    whittle setup medium          download what medium models are made from (also: tiny)
    whittle setup memory          download the embedding model memory is searched by meaning with (about 350 MB)
    whittle setup NAME            install what a model's lab uses, from its lockfile
    whittle check                 what's set up, what to run next, and is the Mac ready for heavy work?
      --on-battery                on any command that teaches or scores: go ahead unplugged (it still
                                  needs the charge, and stops below 30%)
    whittle add NAME              add a shared model (or a FILE, a FOLDER/, or a GitHub repository of them), with the
                                  adapter shared with it, if any, so its reader works from the first request
    whittle remove NAME           remove one you added
    whittle connect SITE          connect a site in your browser, such as: whittle connect linear
    whittle connect SITE key      the same, with a key you make
    whittle disconnect SITE       sign out of it
    whittle secret                the tokens saved for the large model's commands to use, and what each is for.
                                  A model only ever sees the name, never the token
    whittle secret add NAME       save one in your Keychain, from a page in your browser, such as:
                                  whittle secret add GITHUB_TOKEN --program gh --site api.github.com
                                  It's used without asking only for those; --header NAME if it goes in another header
    whittle secret allow NAME     add a --site or --program to what it's for (remove NAME forgets it)
    whittle secret run NAME -- PROGRAM ARGS
                                  run a program it's for with it, hidden in what's printed
    whittle attach opencode       have opencode use Whittle's large models and tools, through whittle serve
                                  (also: pi). Shows what changes and asks first. --remove undoes it
    whittle attach mcp            what to add to an MCP app's settings so it uses whittle mcp
    whittle attach raycast        how to get Whittle in Raycast, through Whittle Assistant
    whittle help COMMAND          just that command (whittle help build, whittle help settings)

  In the TUI too, kept as commands for scripts and --json
    whittle tui                   your models, what Whittle did, what it missed, settings, evals, memory, jobs and chat,
                                  a screen each, in the terminal (whittle on its own opens it too). Add, remove and teach
                                  from there, and install what a lab needs, each asked first, with a bar for
                                  long work (? for the keys, q to quit)
    whittle list                  show your models, by what they're for and what they need (--json)
    whittle show NAME             what a model is for, some examples, how its answers are checked, and its score
    whittle stats [MODEL]         what Whittle did: requests by model, how each came out and how long it took,
                                  busiest hours, what was missed, model servers and teaching (--days N, --json)
    whittle stats sessions        the latest chats, and what each took (--days N, --json)
    whittle stats session [N]     where one's time went: each model call, tool and agent against time, and what
                                  stands out (--json)
    whittle stats off             keep nothing more (on to start again; keep DAYS, 90 at first; forget wipes it)
    whittle retro                 what went wrong: failed checks, and numbered requests no model was right for (--json)
    whittle retro NAME            have the large model suggest better words for one (retro undo NAME, retro clear)
    whittle retro teach NAME 1 2  have a model take requests 1 and 2 from now on
    whittle retro new NAME 1 2    start building a model from them (--about "what it's for")
    whittle retro forget 1 2      drop them
    whittle good [ID] [NOTE]      say the last answer from this terminal was good, or one by its number
    whittle bad [ID] [NOTE]       or that it was bad
    whittle memory                what agents on this Mac remembered, newest first (recent EFFORT for one effort)
    whittle memory search WORDS   find memories, even misspelt (--effort NAME, --kind KIND; forget ID drops one)
    whittle jobs                  what's scheduled, when it's next and how it last went (--json)
    whittle jobs add WHEN WHAT    set one, after asking (--yes), such as:
                                  whittle jobs add "every weekday at 9" "summarise what changed in this folder" --folder .
                                  A small model does it if one can, else the large one. It only looks
        --remind                  only remind you of it (--look for a small model, --ask for the large one)
        --folder DIR              what the large model may read. Without it, it can look online and reads nothing
    whittle jobs show ID          the whole answer of its latest run, or of a run (jobs history [ID] lists them)
    whittle jobs run ID           do it now (pause ID, resume ID, cancel ID)
    whittle jobs change ID        change it, after asking (--when WHEN, --what WHAT, --folder DIR)
    whittle update                get the shared adapters for your models and the orchestrator, again if one failed

  Started by apps
    whittle serve                 let agents and apps on this Mac use your models
    whittle serve stop            stop serving; it starts again when an agent needs it
    whittle serve specialists off stop small models answering /v1 requests they're sure of first (on again with on)
    whittle mcp                   for agents that speak the Model Context Protocol (whittle attach mcp):
                                  a tool for each small model, such as timezone, small_model to pick one,
                                  calculate, the shared memory, web_search and web_fetch
    whittle acp                   for editors and apps that speak the Agent Client Protocol
    whittle clean < FILE          hide private things in text (--json)

  Comparing large models
    whittle eval NAME             score a large model on this Mac and keep how it went: speed, tool calls,
                                  refs and JSON, each case checked by rule
        --suite S[,S]             only these suites: speed, tools, refs, json, or yours (whittle eval suites)
        --repeat N                ask each case N times (3 at first)
        --cold                    stop it first, if Whittle started it, so how long it takes to load is measured
        --temperature T           sample at T, not as its server does by default
        --skill SKILL             ask each case without a skill and with it, and say where it helped
        --effort LEVEL            how much it thinks first: none, low, medium, high or xhigh (its default if
                                  not said). Kept with the run, and shown beside it
        --json                    for other programs
    whittle eval                  the latest runs (--json)
    whittle eval compare A B      the latest run of each of two models, side by side (--json)
    whittle eval suites           the suites there are, Whittle's and yours, how many cases each has and where
                                  yours came from (--json)
    whittle eval add FILE|NAME    add a suite from a file, or one shared in the index, once it passes the checks
                                  that need no model and you've said yes (--yes to agree without being asked)
    whittle eval remove NAME      remove one of yours (--yes)
    whittle eval search [WORDS]   find suites people have shared
    whittle eval make             have a large model write a suite, checked and tried before it's kept
        --skill NAME|FOLDER       for a skill: whittle skills lists those Whittle has
        --model NAME              for a small model, from its model.json and tests
        --about "TEXT"            for what you describe
        --writer LARGE            the large model that writes it (the default if not said)
        --cases N                 how many cases to ask for (8)
        --reference LARGE         the one that must pass each case kept (the writer if not said)
        --out FILE                save it here, not in ~/.whittle/evals
        --yes                     save it without asking
        --json                    for other programs
    whittle eval make --brief     print how to write a suite, for any other model or agent
    whittle eval make --draft FILE
                                  check a suite someone else wrote with every check, the reference large model
                                  too if there is one, and say what to put right. It isn't added
                                  (--reference LARGE, --json)

  Settings
    whittle settings              every setting, what it is now and the command to change it (--json)
    whittle help settings         the commands that change them

  Building and sharing models
    whittle help build            make, guide, verify, practice, review, test, train, share, publish and the rest
  """

  @help_settings """
  Settings
    whittle settings              every setting, what it is now and the command to change it (--json for apps)
    whittle engine                what runs tiny and medium (mlx, llama.cpp, splash or openai)
    whittle engine SIZE KIND [MODEL] [--at URL] [--port N] [--key-from FILE]
                                  such as: whittle engine tiny llama.cpp unsloth/Qwen3.5-0.8B-GGUF:Q8_0
    whittle engine stop           stop the model servers Whittle started, which otherwise stay loaded
    whittle engine idle MINUTES   how long a model server stays loaded unused (60 at first; also settings idle)
    whittle stop                  unload every model now, and stop serving; they start again when needed
    whittle large                 the large models, which take what no small one does and write examples,
                                  and those that can be installed with one command
    whittle large add NAME        install one from its recipe: its files and what runs it, after asking (--yes)
    whittle large add NAME KIND MODEL [--at URL] [--port N] [--key-from FILE]
                                  KIND is mlx, llama.cpp, splash or openai, such as:
                                  whittle large add qwen mlx mlx-community/Qwen3.5-9B-MLX-4bit
    whittle large default NAME    the one used unless another is picked (remove NAME to drop one)
    whittle large effort NAME LEVEL
                                  how much it thinks first when it answers you or an agent: none, low, medium,
                                  high or xhigh, or default (medium for a model with levels, else none).
                                  Whittle's own work always asks for the least
    whittle auto                  whether commands and changes go ahead without asking (on, off). It's on at first.
                                  It still asks before what could lose something: deleting, writing over a
                                  file, git reset --hard, dropping data, sudo, reading keys, publishing
    whittle websearch             where the agent searches the web
    whittle websearch URL         have it search with your SearXNG (--key-from FILE), not DuckDuckGo
                                  (whittle websearch duckduckgo to go back)
    whittle folders FOLDER        say where your Git repositories are
    whittle rules                 rules learned here, which say which small model a request is for before one is asked
    whittle rules learn           have a model on this Mac propose more. Only those that are never wrong are kept
    whittle rules remove [NAME]   forget them, all or one model's
    whittle orchestrator          whether the medium model looks into what Whittle isn't sure of, asking several
                                  specialists, then answers or hands the large model what they found
    whittle orchestrator on       turn it on (off to stop). It's off at first
    whittle orchestrator score    compare it with picking one model, and with finding every specialist part by part
                                  first, on routing requests and compound ones
        --apply                   and turn on whichever does as well on those and better on compound ones
    whittle orchestrator identify find the specialists each part of a request needs (rules, the medium model)
                                  and ask those that only look before the orchestrator does (on, off)
    whittle orchestrator agents   in an editor or app, split a request that's several things to look up between
                                  agents, and have the large model write one answer from what they found (on, off;
                                  score says how often it's split as it should be)
    whittle orchestrator skills score
                                  how often it chooses the skill that suits a request, and none when none does
    whittle orchestrator teach    teach the medium model an adapter for it, from what your specialists say, at most
                                  90 minutes. It's kept only if it then scores as above (--apply turns it on too;
                                  --write makes what it's taught from again; --score scores the last one again)
    whittle serve specialists off stop small models answering /v1 requests they're sure of first (on again with on)
    whittle stats off             keep nothing more (on to start again; keep DAYS, 90 at first; forget wipes it)
  """

  @help_build """
  Building and sharing models
    whittle make "WHAT IT'S FOR"  have the large model build a small one
        --brief                   or print what to ask of any other model
        --draft FILE              and check and score what it wrote (--json)
    whittle guide                 how to build a model safely, and the ways things can look
    whittle guide look NAME       the rules to design by, for any agent
    whittle verify FILE           check a model, or a model's FOLDER/, without adding it
    whittle practice [NAME]       have the large model write examples (--count 500)
    whittle review [NAME]         check the examples
    whittle test [NAME]           score a model, or the router: whittle test router
    whittle train NAME            teach the tiny model that reads a request for schedule, timezone, curl
                                  or maths, scored on its tests.json, and switched on only if it passes
        --from FOLDER/            its model.json and tests.json from here (as whittle-models' models/NAME/), not as added
        --write                   write what it's taught from again
        --score                   score what it was taught again, without teaching it, as when checks change
    whittle search [WORDS]        find models people have shared
    whittle share NAME            save a model as a file, or a folder with its lab, to give someone
    whittle publish NAME          share it with everyone, from your GitHub, and ask for it to be listed
                                  A chain is a model that's other models in turn, each about what the one
                                  before gave: "kind": "chain" with "steps" (see whittle guide)
    whittle skills                list the skills models can use
    whittle skill add NAME        let models use one of yours (remove NAME to stop)
    whittle models check DIR      check every model in a repository of them, in DIR/models/NAME/, as whittle-models' CI does
    whittle models pin DIR        and write its index.json for a Mac and iphone.json for an iPhone, beside it,
                                  each model in the list of each device it's for, pinned to the commit that last changed it
                                  (--repo OWNER/NAME, --out FILE, --online to check those listed from elsewhere,
                                  and download and check each adapter pinned, too)
    whittle models adapter NAME --out DIR
                                  pack the adapter taught here for NAME (or orchestrator) to share: its files in
                                  DIR/NAME/, its pin in DIR/NAME.json, and the commands to publish it (--repo OWNER/NAME)
    whittle connector list        the sites Whittle knows how to get into, and how
    whittle connector draft HOST  find out how to get into a new site, such as api.example.com, and draft a connector
    whittle connector add FILE    add a connector, once you've read what it does
    whittle connector remove HOST remove one you added
    whittle servers               the MCP servers the large model has in whittle acp, such as in an editor
    whittle servers add NAME ADDRESS
    whittle servers add NAME -- PROGRAM ARGS
                                  add one, at a web address or run as a program, once you've read what it is
    whittle servers test NAME     connect to it and list its tools (servers remove NAME drops it)
  """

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

    case run(argv) do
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
  defp run([help]) when help in ["help", "--help", "-h"], do: IO.puts(@help)
  defp run(["help", "all"]), do: IO.puts(@help_all)
  defp run(["help", "build"]), do: IO.puts(@help_build)
  defp run(["help", "settings"]), do: IO.puts(@help_settings)

  defp run(["help", command]) do
    case helped(command) do
      [] -> {:error, "There's no command called #{command}. Try: whittle help all"}
      blocks -> {:ok, Enum.join(blocks, "\n")}
    end
  end

  defp run(["settings"]), do: {:ok, Whittle.Settings.said()}
  defp run(["settings", "--json"]), do: {:ok, JSON.encode!(Whittle.Settings.all())}
  defp run(["settings", "--rows", "--json"]), do: json(Whittle.App.settings())
  defp run(["check", "--json"]), do: json(Whittle.App.check())
  defp run(["large", "--json"]), do: json(Whittle.App.large())
  defp run(["rules", "--json"]), do: json(Whittle.App.rules())
  defp run(["search", "--json" | words]), do: with({:ok, found} <- Whittle.App.search(Enum.join(words, " ")), do: json(found))
  defp run(["memory", "--json"]), do: with({:ok, found} <- Whittle.App.memory(""), do: json(found))

  defp run(["memory", "search", "--json" | words]),
    do: with({:ok, found} <- Whittle.App.memory(Enum.join(words, " ")), do: json(found))

  defp run(["add", source, "--json"]), do: with({:ok, preview} <- Whittle.App.preview(source), do: json(preview))
  defp run(["add", source, "--agree", agree]), do: with({:ok, said} <- Whittle.App.add(source, agree), do: {:ok, noted(said)})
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

  defp run(["list"]) do
    drafts =
      for m <- Models.drafts(),
          do:
            "  #{String.pad_trailing(m["name"], 14)}#{plural(length(Models.requests(m["name"])), "request")} so far  #{m["about"]}"

    # Whittle has none of its own.
    said = if Decide.all() == [], do: "No models have been added. To add the starter set: whittle setup", else: Decide.said()
    {:ok, Enum.join([said | if(drafts == [], do: [], else: ["Being built\n" <> Enum.join(drafts, "\n")])], "\n\n")}
  end

  defp run(["run" | rest]) do
    case OptionParser.parse(rest,
           strict: [
             model: :string,
             file: :string,
             json: :boolean,
             raw: :boolean,
             why: :boolean,
             yes: :boolean,
             command: :string,
             target: :string,
             repo: :string,
             count: :integer,
             effort: :string
           ]
         ) do
      {opts, [request], []} ->
        # Stdin is only read when it's asked for: what starts Whittle may leave it open.
        with :ok <- effort_given(opts[:effort]), {:ok, text} <- given(opts[:file]) do
          # Noted as one request, whatever answers it (see `Whittle.Stats`). --why only looks.
          picks = if json?(text), do: Capabilities.name("jq")
          # Only a model named with --model is "named": JSON going to the one that picks from it is a rule.
          noted = [model: opts[:model] || picks, source: if(!opts[:model] and picks, do: :rule), stats: opts[:why] != true]

          Stats.request(:run, request, noted, fn ->
            cond do
              opts[:why] -> why(request, text, opts)
              is_binary(opts[:file]) and Scan.kind(opts[:file]) != nil and Scan.only_words?(request) -> own(text, opts)
              # What a command runs on, once it's settled, is only for a model that runs commands.
              Enum.any?(@settled, &opts[&1]) -> request |> Kit.plan(opts) |> raw(opts) |> doing(opts[:yes], opts[:json])
              jq = Capabilities.name("jq") -> jq(request, text, jq, opts)
              true -> running(request, text, opts)
            end
          end)
        end

      _ ->
        {:error, ~s(Try: whittle run "REQUEST")}
    end
  end

  defp run(["show", name]), do: with({:ok, m} <- Models.find(name), do: {:ok, shown(m)})
  defp run(["show" | _]), do: {:error, "Say which model, such as: whittle show NAME. To see them all: whittle list"}

  defp run(["serve"]), do: serve(false)
  defp run(["serve", "--auto"]), do: serve(true)

  # For pi, which runs this for the key as it starts: it makes sure Whittle's serving first.
  defp run(["serve", "--key"]) do
    case Service.ensure() do
      :ok -> {:ok, Service.key()}
      error -> error
    end
  end

  defp run(["serve", "stop"]), do: Service.stop()
  defp run(["serve", "specialists"]), do: {:ok, Service.Specialists.said()}
  defp run(["serve", "specialists", on_off]) when on_off in ["on", "off"], do: Service.Specialists.set(on_off == "on")

  defp run(["connect", site]), do: connect(site, [])
  defp run(["connect", site, "key"]), do: connect(site, key: true)

  defp run(["disconnect", site]) do
    if host = Connect.host(site),
      do: Connect.close(host),
      else: {:error, "Say which site, such as: whittle disconnect linear"}
  end

  defp run(["secret" | rest]), do: Whittle.Secrets.Command.run(rest, if(terminal?(), do: &yes?/1))

  defp run(["connector", "list"]) do
    {:ok,
     Whittle.Connectors.all() |> Map.values() |> Enum.sort_by(& &1["name"]) |> Enum.map_join("\n\n", &Whittle.Connectors.shown/1)}
  end

  defp run(["connector", "show", site]) do
    case Connect.host(site) |> Whittle.Connectors.get() do
      nil -> {:error, "There's no connector for #{site}. Draft one with: whittle connector draft #{site}"}
      c -> {:ok, Whittle.Connectors.shown(c)}
    end
  end

  defp run(["connector", "draft", site]) do
    host = site |> String.replace(~r"\Ahttps://", "") |> String.split("/") |> hd() |> String.downcase()

    cond do
      Whittle.Connectors.get(host) ->
        {:error, "Whittle knows #{Connect.name(host)} already: whittle connector show #{host}"}

      Whittle.Connectors.problems(%{"host" => host, "name" => host, "short" => "x"}) != [] ->
        {:error, "Say which site, such as: whittle connector draft api.example.com"}

      true ->
        IO.puts("Finding out how #{host} lets apps in…")
        {:ok, d} = Whittle.Connectors.draft(host)
        notes = Enum.map_join(d.notes, "", &"\n  #{&1}")

        {:ok,
         "#{Whittle.Connectors.shown(d.connector)}#{if notes != "", do: "\n\nWhat was found:" <> notes}" <>
           "\n\nRead it, change what's wrong, then add it with: whittle connector add #{d.saved}"}
    end
  end

  defp run(["connector", "add", file]) do
    with {:ok, text} <- File.read(file) |> or_say("There's no file at #{file}."),
         {:ok, %{} = c} <- JSON.decode(text) |> or_say("#{file} isn't a connector."),
         [] <- Whittle.Connectors.problems(c) do
      cond do
        not terminal?() ->
          {:error, "Add it in a terminal, so you can read what it does first."}

        agree?("#{Whittle.Connectors.shown(c)}\n\nOnly add connectors from people you trust. Add #{c["name"]}? [y/N] ") ->
          Whittle.Connectors.add(c)

        true ->
          {:ok, "Not added."}
      end
    else
      [_ | _] = why -> {:error, "It can't be added:\n  " <> Enum.join(why, "\n  ")}
      error -> error
    end
  end

  defp run(["connector", "remove", site]), do: Whittle.Connectors.remove(Connect.host(site) || site)

  defp run(["acp"]), do: ACP.serve()
  # The MCP servers ACP sessions get. Adding one is read and agreed to first: in
  # a terminal, or, for an app, shown with --json and then added with --agree.
  defp run(["servers"]), do: servers()

  defp run(["servers", "--json"]),
    do:
      json(
        for {name, s} <- Enum.sort(Whittle.MCPServers.all()), do: Map.merge(s, %{name: name, shown: Whittle.MCPServers.shown(s)})
      )

  defp run(["servers", "add", name | rest]), do: add_server(name, rest, %{})

  defp run(["servers", "remove", name]),
    do: with(:ok <- Whittle.MCPServers.remove(name), do: {:ok, "Removed #{name}."})

  defp run(["servers", "test", name]) do
    with %{} = server <- Whittle.MCPServers.all()[name] || {:error, "There's no server called #{name}."},
         {:ok, connected} <- Whittle.ACP.MCPClient.connect(Whittle.MCPServers.given(name, server)) do
      tools = Enum.map_join(connected.tools, "\n", &"  #{&1["name"]}")
      Whittle.ACP.MCPClient.close(connected)
      {:ok, "#{name} answers, with #{length(connected.tools)} tools:\n#{tools}"}
    end
  end

  defp run(["servers" | _]),
    do:
      {:error,
       "Try: whittle servers, servers add NAME ADDRESS, servers add NAME -- PROGRAM ARGS, servers test NAME or servers remove NAME"}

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

  defp run(["engine"]), do: {:ok, Whittle.Engine.said()}

  defp run(["engine", "stop"]) do
    case Whittle.Engine.halt_all() do
      [] -> {:ok, "No model server Whittle started is running."}
      ports -> {:ok, "Stopped the model servers at #{Enum.map_join(ports, ", ", &"port #{&1}")}."}
    end
  end

  # Every model unloaded at once, and the server agents use: they start again when needed.
  defp run(["stop"]), do: {:ok, Whittle.Engine.stop_everything()}

  defp run(["engine", "idle", minutes]), do: Whittle.Engine.idle(minutes)

  defp run(["engine", size, kind | rest]) do
    case OptionParser.parse(rest, strict: [at: :string, port: :integer, key_from: :string]) do
      {opts, model, []} when length(model) <= 1 -> Whittle.Engine.put(size, kind, [model: List.first(model)] ++ opts)
      _ -> {:error, "Try: whittle engine tiny llama.cpp unsloth/Qwen3.5-0.8B-GGUF:Q8_0"}
    end
  end

  defp run(["large"]) do
    recipes =
      case Whittle.Large.recipes() do
        {:ok, [_ | _] = all} ->
          Whittle.Large.keep(all)

          "\n\nTo install with one command, whittle large add NAME:\n" <>
            Enum.map_join(all, "\n", &("  " <> Whittle.Large.Recipe.line(&1)))

        _ ->
          ""
      end

    effort =
      if Teacher.all() != %{},
        do:
          "\nHow much one thinks first when it answers you or an agent: whittle large effort NAME #{Enum.join(@efforts, "|")}|default",
        else: ""

    {:ok, Teacher.said() <> effort <> recipes}
  end

  # One argument: from its recipe. More: a model you have, run on KIND.
  defp run(["large", "add", name | rest]) do
    case OptionParser.parse(rest, strict: [yes: :boolean, port: :integer]) do
      {opts, [], []} -> Whittle.Large.install(name, yes: opts[:yes], port: opts[:port], ask: if(terminal?(), do: &yes?/1))
      _ -> large_add(name, rest)
    end
  end

  defp run(["large", "default", name]), do: Teacher.make_default(name)
  defp run(["large", "effort", name, level]), do: Teacher.effort(name, level)

  defp run(["large", "effort" | _]),
    do: {:error, "Try: whittle large effort NAME LEVEL, where LEVEL is #{Enum.join(@efforts, ", ")}, or default"}

  defp run(["large", "remove", name]), do: Teacher.remove(name)

  defp run(["large" | _]),
    do:
      {:error,
       "Try: whittle large, whittle large add NAME, whittle large add NAME KIND MODEL, default NAME, effort NAME LEVEL or remove NAME"}

  defp run(["websearch"]) do
    case Whittle.ACP.Web.searxng() do
      nil -> {:ok, "The agent searches with DuckDuckGo."}
      s -> {:ok, "The agent searches with #{s["searxng"]}#{if s["key_from"], do: ", with the key in #{s["key_from"]}"}."}
    end
  end

  defp run(["websearch", "duckduckgo"]), do: Whittle.ACP.Web.use(nil)

  defp run(["websearch", "http" <> _ = url | rest]) do
    case OptionParser.parse(rest, strict: [key_from: :string]) do
      {opts, [], []} -> Whittle.ACP.Web.use(url, opts[:key_from])
      _ -> run(["websearch", "?"])
    end
  end

  defp run(["websearch" | _]),
    do: {:error, "Try: whittle websearch https://searx.example/ --key-from FILE, or whittle websearch duckduckgo"}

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

  defp run(["list", "--json"]), do: json(Whittle.App.list())

  defp run(["practice" | rest]) do
    case OptionParser.parse(rest, strict: [count: :integer]) do
      {opts, names, []} ->
        with {:ok, name} <- one_name(names), :ok <- safe(), :ok <- Teacher.ready(), :ok <- start_test_server() do
          IO.puts("Press Ctrl-C to stop; everything written is saved.")
          Practice.write(name, opts[:count] || 500, &say/1)
        end

      _ ->
        {:error, "Try: whittle practice --count 500"}
    end
  end

  defp run(["review" | names]) do
    with {:ok, name} <- one_name(names) do
      # A shuffle, so checking only a few is still a fair sample.
      unchecked = name |> Practice.load() |> Enum.filter(&(&1["review"] == nil)) |> Enum.sort_by(&:erlang.phash2(&1["id"]))
      review(name, unchecked, length(unchecked))
    end
  end

  defp run(["test", "router"]) do
    rows = Router.score(Router.build())

    for r <- rows, not r.pass, do: IO.puts("#{r.got || "none"} (should be #{r.want || "none"}): #{r.request}")

    {:ok,
     for {want, label} <- [
           {Router.shell(), "Sent to #{Router.shell() || "the shell model"} when it should be"},
           {nil, "Left alone when it should be"}
         ],
         into: "" do
       of = Enum.filter(rows, &(&1.want == want))
       "#{label}: #{Enum.count(of, & &1.pass)} of #{length(of)}\n"
     end
     |> String.trim()}
  end

  defp run(["test" | names]) do
    with {:ok, name} <- one_name(names),
         {:ok, kit} <- Models.find(name),
         true <- Whittle.Kit.Score.part?(kit) and File.exists?(Path.join(kit["dir"], "tests.json")) do
      picks(kit)
    else
      _ -> scored(names)
    end
  end

  defp run(["train" | rest]) do
    case OptionParser.parse(rest, strict: [from: :string, write: :boolean, score: :boolean]) do
      {opts, [name], []} ->
        with {:ok, kit, tests} <- trainee(name, opts[:from]), :ok <- if(opts[:score], do: :ok, else: ready()) do
          IO.puts("Press Ctrl-C to stop; nothing half taught is kept.")
          say = &IO.puts/1

          result =
            if opts[:score],
              do: Whittle.Reads.Train.rescore(kit, tests, say: say),
              else: Whittle.Reads.Train.run(kit, tests, say: say, write: opts[:write])

          with {:ok, result} <- result, do: {:ok, "\n" <> Whittle.Reads.Train.said(name, result)}
        end

      _ ->
        {:error, "Try: whittle train NAME, or whittle train NAME --from whittle-models/models/NAME/"}
    end
  end

  defp run(["check"]) do
    {models, parts} = Enum.split_with(Preflight.parts(), &(&1.id == :models))
    {needed, optional} = Enum.split_with(parts, &(not &1.optional))

    {:ok,
     Enum.join(
       [
         "Models\n" <> Preflight.shown(models),
         "What runs the models\n" <> Preflight.shown(needed),
         "Optional\n" <> Preflight.shown(optional),
         "For heavy work, such as whittle practice and whittle test\n" <> Preflight.shown(Preflight.checks())
       ],
       "\n\n"
     )}
  end

  defp run(["setup" | flags]) when flags == [] or hd(flags) |> binary_part(0, 1) == "-" do
    case OptionParser.parse(flags,
           strict: [
             yes: :boolean,
             uv: :boolean,
             tiny: :boolean,
             medium: :boolean,
             memory: :boolean,
             models: :boolean
           ]
         ) do
      # Someone who isn't there can't be asked, so it's no.
      # The starter set is the one choice with an answer that isn't no: Enter takes it, or the names typed.
      {opts, [], []} ->
        Setup.start(
          [
            ask: if(terminal?(), do: &yes?/1, else: fn _ -> false end),
            choose: if(terminal?(), do: &IO.gets/1),
            # The shared adapters' downloads, as a bar on a terminal.
            shared: &Whittle.Progress.on_terminal(fn -> Whittle.Shared.sync(&1) end)
          ] ++ opts
        )

      _ ->
        {:error, "Try: whittle setup --yes"}
    end
  end

  defp run(["setup", size]) when size in ["tiny", "medium"], do: Setup.download(size)

  defp run(["setup", "memory"]) do
    IO.puts("Downloading #{Whittle.Memory.model()}, #{Setup.size(:memory)}, so memory is searched by meaning too…")
    Setup.download("memory")
  end

  defp run(["setup", "decider"]), do: {:error, Decider.removed()}

  # What a lab uses is someone else's, so it's only installed once someone here says so.
  defp run(["setup", name]) do
    with {:ok, %{"lab" => _} = model} <- Models.find(name) |> lab_or(name),
         true <- File.exists?(Path.join([model["dir"], "lab", "package.json"])) || :nothing do
      cond do
        not terminal?() ->
          {:error, "Run this in a terminal, so you can say yes: whittle setup #{name}"}

        yes?("Install what #{name}'s lab uses, from its package-lock.json, with npm ci --ignore-scripts? [y/N] ") ->
          Whittle.Progress.on_terminal(fn -> Share.install(name) end)

        true ->
          {:ok, "Nothing was installed."}
      end
    else
      :nothing -> with({:ok, m} <- Models.find(name), do: lab_ready(m))
      error -> error
    end
  end

  defp run(["setup" | _]), do: {:error, "Try: whittle setup, or whittle setup tiny, medium or memory"}

  defp run(["retro"]) do
    IO.puts(Whittle.Retro.report())
    IO.puts("\n" <> missed())
    reteach()

    for p <- Whittle.Retro.proposals(), p = shadowed(p) do
      sizes = if p.ladder == [], do: "only its own size", else: "#{Enum.join(p.ladder, " and ")} first"

      if yes?("\n#{p.model}: #{p.why}\nHave it try #{sizes}? [y/N] ") do
        Whittle.Retro.keep(p.model, %{"ladder" => p.ladder})
        IO.puts("Done. To put it back: whittle retro undo #{p.model}")
      end
    end

    {:ok, "\nTo have the larger model suggest better words for one: whittle retro NAME"}
  end

  defp run(["retro", "--json"]), do: {:ok, JSON.encode!(%{missed: Missed.groups()})}
  defp run(["retro", "clear"]), do: with(:ok <- Whittle.Retro.clear(), do: {:ok, "Forgotten."})
  defp run(["retro", "undo", name]), do: Whittle.Retro.undo(name)

  defp run(["retro", "teach", name | numbers]) when numbers != [] do
    with {:ok, ids} <- ids(numbers), {:ok, requests} <- Missed.teach(name, ids) do
      case Models.get(name) do
        {:ok, _} ->
          # By the router, or as Whittle decides now: a model with commands is never the router's.
          router = Router.build()
          suggest = Missed.suggester()

          taken =
            Enum.count(requests, &(elem(Router.pick(router, &1), 0) == name or match?({^name, _}, suggest.(&1))))

          {:ok,
           ("#{name} now takes #{taken} of #{length(requests)}." <>
              if(taken < length(requests), do: " Teach it a few more like the rest.", else: ""))
           |> noted()}

        _ ->
          {:ok, "Added to #{name}, which is still being built."}
      end
    end
  end

  defp run(["retro", "new", name | rest]) do
    case OptionParser.parse(rest, strict: [about: :string]) do
      {[about: about], [_ | _] = numbers, []} ->
        with {:ok, ids} <- ids(numbers), {:ok, count} <- Missed.start(name, about, ids) do
          {:ok,
           noted(
             "Started #{name} from #{plural(count, "request")}. Next it needs tests and a way to check its answers. Nothing has been trained. First read: whittle guide"
           )}
        end

      _ ->
        run(["retro", "new"])
    end
  end

  defp run(["retro", "forget" | numbers]) when numbers != [] do
    with {:ok, ids} <- ids(numbers), do: Missed.forget(ids)
  end

  # These words always mean what they do here. A model named like one is tuned with --model.
  defp run(["retro", word | _]) when is_map_key(@retro, word),
    do: {:error, "Try: #{@retro[word]}. For a model called #{word}: whittle retro --model #{word}"}

  defp run(["retro", "--model", name]), do: tune(name)
  defp run(["retro", "-" <> _ | _]), do: {:error, "Try: whittle retro, or whittle retro NAME"}
  defp run(["retro", name]), do: tune(name)

  defp run(["skills"]), do: {:ok, Skills.list()}
  defp run(["skill", "add", name]), do: Skills.add(name)
  defp run(["skill", "remove", name]), do: Skills.remove(name)

  defp run(["rules"]), do: {:ok, Decider.said()}
  defp run(["rules", "remove"]), do: Rules.clear()
  defp run(["rules", "remove", name]), do: Rules.clear(name)

  defp run(["rules", "learn"]) do
    IO.puts("Press Ctrl-C to stop.")
    Decider.learn(say: &IO.puts/1)
  end

  defp run(["rules" | _]), do: {:error, "Try: whittle rules, rules learn, or rules remove [NAME]"}
  defp run(["decider" | _]), do: {:error, Decider.removed()}

  defp run(["auto"]), do: {:ok, Whittle.Auto.said()}
  defp run(["auto", on_off]) when on_off in ["on", "off"], do: Whittle.Auto.set(on_off == "on")
  defp run(["auto" | _]), do: {:error, "Try: whittle auto, whittle auto on or whittle auto off"}

  defp run(["orchestrator"]), do: {:ok, Orchestrator.said()}
  defp run(["orchestrator", on_off]) when on_off in ["on", "off"], do: Orchestrator.set(on_off == "on")

  defp run(["orchestrator", "identify"]), do: {:ok, Whittle.Identify.said()}

  defp run(["orchestrator", "identify", on_off]) when on_off in ["on", "off"],
    do: Whittle.Identify.set(on_off == "on")

  defp run(["orchestrator", "agents"]), do: {:ok, Orchestrator.Split.said()}
  defp run(["orchestrator", "agents", on_off]) when on_off in ["on", "off"], do: Orchestrator.Split.set(on_off == "on")
  defp run(["orchestrator", "agents", "score"]), do: Orchestrator.Split.score()

  defp run(["orchestrator", "skills", "score"]), do: Orchestrator.Advice.score()

  defp run(["orchestrator", "score" | rest]) do
    case OptionParser.parse(rest, strict: [apply: :boolean]) do
      {opts, [], []} ->
        IO.puts("Press Ctrl-C to stop; nothing changes until it's scored.")
        Orchestrator.Score.run(apply: opts[:apply] == true, say: &IO.puts/1)

      _ ->
        {:error, "Try: whittle orchestrator score [--apply]"}
    end
  end

  defp run(["orchestrator", "teach" | rest]) do
    case OptionParser.parse(rest, strict: [apply: :boolean, write: :boolean, score: :boolean]) do
      {opts, [], []} ->
        IO.puts("Press Ctrl-C to stop; nothing half taught is used.")
        opts = [apply: opts[:apply] == true, write: opts[:write] == true, say: &IO.puts/1] ++ Keyword.take(opts, [:score])
        if opts[:score], do: Orchestrator.Teach.rescore(opts), else: Orchestrator.Teach.run(opts)

      _ ->
        {:error, "Try: whittle orchestrator teach [--apply] [--write], or whittle orchestrator teach --score"}
    end
  end

  defp run(["orchestrator" | _]),
    do:
      {:error,
       "Try: whittle orchestrator, orchestrator on, orchestrator off, orchestrator score [--apply], orchestrator identify [on|off], orchestrator agents [on|off|score], or orchestrator teach [--apply]"}

  defp run(["eval" | rest]), do: Whittle.Eval.command(rest)

  defp run(["stats", "off"]), do: Stats.set(false)
  defp run(["stats", "on"]), do: Stats.set(true)
  defp run(["stats", "forget"]), do: Stats.forget()
  defp run(["stats", "keep", days]), do: Stats.keep(days)

  defp run(["stats", "sessions" | rest]) do
    case OptionParser.parse(rest, strict: [json: :boolean, days: :integer]) do
      {opts, [], []} ->
        list = Stats.Query.sessions(days: max(opts[:days] || 7, 1))
        {:ok, if(opts[:json], do: JSON.encode!(list), else: Stats.Report.sessions(list))}

      _ ->
        {:error, "Try: whittle stats sessions [--json] [--days N]"}
    end
  rescue
    e -> {:error, "Couldn't read Whittle's stats: #{Exception.message(e)}"}
  end

  defp run(["stats", "session" | rest]) do
    with {opts, args, []} when length(args) <= 1 <- OptionParser.parse(rest, strict: [json: :boolean]),
         %{} = s <- Stats.Query.session(List.first(args)) do
      {:ok, if(opts[:json], do: JSON.encode!(s), else: Stats.Report.session(s))}
    else
      nil -> {:error, "There's no session like that. See: whittle stats sessions"}
      _ -> {:error, "Try: whittle stats session [NUMBER] [--json]"}
    end
  rescue
    e -> {:error, "Couldn't read Whittle's stats: #{Exception.message(e)}"}
  end

  defp run(["stats" | rest]) do
    case OptionParser.parse(rest, strict: [json: :boolean, days: :integer]) do
      {opts, args, []} when length(args) <= 1 ->
        s = Stats.Query.summary(days: max(opts[:days] || 7, 1), model: List.first(args))
        {:ok, if(opts[:json], do: JSON.encode!(s), else: Stats.Report.said(s))}

      _ ->
        {:error, "Try: whittle stats [--json] [--days N] [MODEL], or whittle stats off, on, keep DAYS or forget"}
    end
  rescue
    e -> {:error, "Couldn't read Whittle's stats: #{Exception.message(e)}"}
  end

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

  defp run(["make" | rest]) do
    case OptionParser.parse(rest, strict: [brief: :boolean, draft: :string, json: :boolean]) do
      {[brief: true], [about], []} -> {:ok, Maker.brief(about)}
      {opts, [], []} -> if opts[:draft], do: drafted(opts[:draft], opts[:json]), else: run(["make", "", ""])
      {[], [about], []} -> make(about)
      _ -> {:error, ~s(Try: whittle make "answer questions about our releases")}
    end
  end

  defp run(["verify", file]) do
    with true <- (File.regular?(file) or File.dir?(file)) || {:error, "There's no file called #{file}."},
         {:ok, [model]} <- Share.fetch(Path.expand(file)),
         nil <- unlinked(model) do
      {:ok,
       Enum.join(
         ([Share.summary(model)] ++ Harness.news(model) ++ [Share.advice(model), "It passes Whittle's checks."])
         |> Enum.reject(&is_nil/1),
         "\n\n"
       )}
    end
  end

  defp run(["add", source]) do
    with {:ok, models} <- Share.fetch(source) do
      added =
        Enum.flat_map(models, fn model ->
          {about, question} = Share.asking(model)

          cond do
            # Its lab would run on this Mac, so only someone who's here and has read it can say yes.
            model["lab"] && not terminal?() ->
              IO.puts("#{about}\n\nNot added: #{model["name"]} has a lab, which runs code on this Mac. Add it in a terminal.")
              []

            agree?("#{about}\n\n#{question} [y/N] ") ->
              {ok, message} = Whittle.Progress.on_terminal(fn -> Share.add(model, lab: :agreed) end)
              IO.puts(message)
              if ok == :ok, do: offer_runtime(model["name"])
              if ok == :ok, do: [model["name"]], else: []

            true ->
              IO.puts("Not added.")
              []
          end
        end)

      # Weights only, checked against the index: a reader taught once, so it works from the first request.
      Enum.each(Whittle.Progress.on_terminal(fn -> Share.after_adding(added) end), &IO.puts/1)
      offer_steps(models)
      for said <- changed(), do: IO.puts(said)
      :ok
    end
  end

  defp run(["remove", name]), do: with({:ok, said} <- Share.remove(name), do: {:ok, noted(said)})

  defp run(["search" | words]) do
    with {:ok, list} <- Whittle.Index.all() do
      case Whittle.Index.search(list, Enum.join(words, " ")) do
        [] ->
          {:ok, "None found."}

        found ->
          {:ok,
           Enum.map_join(found, "\n", fn e ->
             newer = if Whittle.Index.readable?(e), do: "", else: "  (needs a newer Whittle)"
             "#{String.pad_trailing(e["name"], 16)}#{e["about"]}  (by #{e["author"]})#{newer}"
           end) <>
             "\n\nTo add one: whittle add NAME"}
      end
    end
  end

  # For a repository of models to share, such as whittle-models: what its CI runs.
  defp run(["models", "check", dir]), do: Whittle.Collection.check(dir)

  defp run(["models", "pin", dir | rest]) do
    case OptionParser.parse(rest, strict: [repo: :string, out: :string, online: :boolean]) do
      {opts, [], []} ->
        with {:ok, lists, said} <- Whittle.Collection.pin_all(dir, opts) do
          out = opts[:out] || Path.join(dir, "index.json")
          phone = Path.join(Path.dirname(out), Whittle.Index.file("iphone"))
          File.mkdir_p!(Path.dirname(out))
          File.write!(out, lists["mac"])
          File.write!(phone, lists["iphone"])
          {:ok, "#{said} Wrote #{out}, and #{phone} for an iPhone."}
        end

      _ ->
        {:error, "Try: whittle models pin DIR [--repo OWNER/NAME] [--out FILE] [--online]"}
    end
  end

  defp run(["models", "adapter", name | rest]) do
    case OptionParser.parse(rest, strict: [out: :string, repo: :string]) do
      {opts, [], []} ->
        if opts[:out],
          do: with({:ok, _, said} <- Whittle.Shared.package(name, Path.expand(opts[:out]), opts), do: {:ok, said}),
          else: {:error, "Say where to pack it: whittle models adapter #{name} --out DIR"}

      _ ->
        {:error,
         "Try: whittle models adapter NAME --out DIR [--repo OWNER/NAME], or whittle models adapter orchestrator --out DIR"}
    end
  end

  defp run(["models" | _]),
    do:
      {:error,
       "Try: whittle models check DIR, or whittle models pin DIR, for a repository with models in models/NAME/, " <>
         "or whittle models adapter NAME --out DIR, to share an adapter taught here. " <>
         "models pin writes index.json for a Mac and iphone.json for an iPhone."}

  # The shared adapters for what's here, again: those that failed, or changed.
  defp run(["update"]) do
    lines = Whittle.Progress.on_terminal(fn -> Whittle.Shared.sync(:all) end)

    cond do
      lines == [] -> {:ok, "The shared adapters pinned for your models are here, and up to date."}
      Enum.any?(lines, &String.starts_with?(&1, "Couldn't")) -> {:error, Enum.join(lines, "\n")}
      true -> {:ok, Enum.join(lines, "\n")}
    end
  end

  defp run(["publish", name]) do
    with {:ok, text} <- Share.export(name) do
      file = "#{name}.model.json"
      File.write!(file, text)
      IO.puts("This is what everyone will see: #{file}\nYour own requests stay here. Read it, as it can't be taken back.\n")
      Whittle.Publish.run(name, &yes?("#{&1} [y/N] "), &IO.puts/1)
    end
  end

  defp run(["share", name]) do
    file = "#{name}.model.json"

    case Share.export_files(name) do
      {:ok, %{"model.json" => text} = files} when map_size(files) == 1 ->
        case File.write(file, text, [:exclusive]) do
          :ok -> {:ok, "Saved #{file}. Whoever you give it to runs: whittle add #{file}"}
          _ -> {:error, "Couldn't save #{file}. Is there one here already?"}
        end

      # Its lab, skills and tests go with it, in a folder.
      {:ok, files} ->
        case File.mkdir(name) do
          :ok ->
            Whittle.Folder.write(name, files)
            {:ok, "Saved #{name}/, with #{map_size(files)} files. Whoever you give it to runs: whittle add ./#{name}"}

          _ ->
            {:error, "Couldn't save #{name}/. Is there one here already?"}
        end

      error ->
        error
    end
  end

  defp run([unknown | _]), do: {:error, "There's no command called #{unknown}. Try: whittle help all"}

  ## Helpers

  # A command's lines from the help, with the lines under each: whittle help train. Skill and skills are one.
  defp helped(command) do
    word = String.trim_trailing(command, "s")

    for text <- [@help_all, @help_settings, @help_build],
        block <- String.split(text, ~r/\n(?=  whittle)/),
        [_, said] <- [Regex.run(~r/\A  whittle "?([a-z]+)/, block)],
        String.trim_trailing(said, "s") == word,
        uniq: true,
        do: block |> String.split(~r/\n(?!   )/) |> hd()
  end

  # A chain needs the models it names. Those missing are offered, each asked about as it's added.
  defp offer_steps(models) do
    missing =
      for %{"kind" => "chain"} = m <- models,
          match?({:ok, _}, Models.find(m["name"])),
          name <- Chain.missing(m),
          uniq: true,
          do: name

    if missing != [] do
      names = Enum.join(missing, ", ")

      if yes?(
           "\nIt uses #{names}, which #{if length(missing) == 1, do: "isn't", else: "aren't"} added. Add #{if length(missing) == 1, do: "it", else: "them"} from the shared models? [y/N] "
         ),
         do: Enum.each(missing, &run(["add", &1])),
         else: IO.puts("It won't run until they're added: whittle add #{Enum.join(missing, " ")}")
    end
  end

  # What a lab needs and isn't here, such as Elixir, is offered to whoever's at a terminal, as whittle tui offers it:
  # installed with mise, or Homebrew, if either is here, with the command said first, and only on a yes.
  defp offer_runtime(name) do
    with true <- terminal?(),
         {:ok, %{"lab" => _} = m} <- Models.find(name),
         {:needs, need} <- Whittle.Lab.status(m),
         %{shown: shown, takes: takes} <- Whittle.Lab.installer(need),
         true <- yes?("\nWhittle can install #{need} with: #{shown}\nIt takes #{takes}. Install it now? [y/N] ") do
      print = fn
        %{line: line} -> IO.puts("  " <> line)
        _ -> :ok
      end

      case Whittle.Progress.with(print, fn -> Whittle.Lab.get(need) end) do
        {:ok, said} -> IO.puts(said)
        {:error, why} -> IO.puts(why)
      end

      case Models.find(name) |> then(fn {:ok, m} -> Whittle.Lab.ready(m) end) do
        {:ok, _} -> IO.puts("#{name}'s lab is ready.")
        {:unready, why} -> IO.puts(why)
      end
    end
  end

  # Once what the orchestrator chooses between has changed, a line says so. Only said, never asked.
  defp noted(said), do: Enum.join([said | changed()], "\n")

  @doc "A line if the orchestrator is out of date, as what it chooses between has changed. `whittle tui` says it too."
  def changed, do: Enum.reject([Orchestrator.Teach.changed()], &is_nil/1)

  # Teaching it takes most of an hour, so it's only said.
  defp reteach do
    if said = Orchestrator.Teach.changed(), do: IO.puts("\n" <> said)
  end

  defp tune(name) do
    with {:ok, change, scores} <- Whittle.Retro.suggestion(name) do
      IO.puts(
        "The larger model suggests adding#{if change["more_instructions"], do: " to its instructions:\n  #{change["more_instructions"]}", else: ":"}"
      )

      for [a, b] <- change["more_examples"] || [], do: IO.puts("  Example: #{a}\n    #{b}")
      IO.puts(Whittle.Retro.said(scores))

      keep? = yes?("Keep it? [y/N] ")
      Stats.training("retro #{name}", scores: scores, kept: keep?)

      if keep?,
        do: with(:ok <- Whittle.Retro.keep(name, change), do: {:ok, "Kept. To put it back: whittle retro undo #{name}"}),
        else: {:ok, "Nothing changed."}
    end
  end

  # Trying a smaller size is only offered once it's been seen to say the same.
  defp shadowed(%{shadow: size} = p) do
    {:ok, model} = Models.get(p.model)
    IO.puts("\nTrying #{size} on what #{p.model} got right…")

    case Worker.with(fn port -> Whittle.Retro.shadow(model, size, &Whittle.Retro.tried(port, &1, &2)) end) do
      {same, of} = seen ->
        if Whittle.Retro.same_enough?(seen) do
          %{p | why: "#{size} said the same as #{model["size"]} #{same} times of #{of}."}
        else
          IO.puts("#{size} said the same #{same} times of #{of}, which isn't enough.")
          nil
        end

      _ ->
        nil
    end
  end

  defp shadowed(p), do: p

  defp large_add(name, [kind | rest]) do
    case OptionParser.parse(rest, strict: [at: :string, port: :integer, key_from: :string]) do
      {opts, model, []} when length(model) <= 1 -> Teacher.add(name, kind, [model: List.first(model)] ++ opts)
      _ -> {:error, "Try: whittle large add qwen mlx mlx-community/Qwen3.5-9B-MLX-4bit"}
    end
  end

  defp large_add(_, _),
    do: {:error, "Try: whittle large add glimmer, or whittle large add qwen mlx mlx-community/Qwen3.5-9B-MLX-4bit"}

  defp yes?(question), do: match?("y" <> _, IO.gets(question))

  defp servers do
    case Enum.sort(Whittle.MCPServers.all()) do
      [] ->
        {:ok, "No MCP servers. Add one with: whittle servers add NAME ADDRESS, or whittle servers add NAME -- PROGRAM ARGS"}

      all ->
        {:ok, Enum.map_join(all, "\n", fn {name, s} -> "#{String.pad_trailing(name, 16)} #{Whittle.MCPServers.shown(s)}" end)}
    end
  end

  # Options come before "--"; what follows is the program's own.
  defp add_server(name, ["--json" | rest], opts), do: add_server(name, rest, Map.put(opts, :json, true))
  defp add_server(name, ["--agree", agree | rest], opts), do: add_server(name, rest, Map.put(opts, :agree, agree))
  defp add_server(name, ["--" | given], opts), do: add_server(name, given, opts, :given)
  defp add_server(name, given, opts), do: add_server(name, given, opts, :given)

  defp add_server(name, given, opts, :given) do
    alias Whittle.MCPServers

    with {:ok, server} <- MCPServers.preview(name, given) do
      agree = MCPServers.agreement(name, server)

      runs =
        if server["command"],
          do: "Whittle will run this, as you, whenever the large model is in a session:",
          else: "Whittle will connect to:"

      cond do
        opts[:agree] == agree ->
          with :ok <- MCPServers.add(name, server), do: {:ok, "Added #{name}."}

        opts[:agree] ->
          {:error, "That isn't what was shown, so it wasn't added. Look again."}

        opts[:json] ->
          json(Map.merge(server, %{name: name, shown: MCPServers.shown(server), about: runs, agree: agree}))

        not terminal?() ->
          {:error, "Add it in a terminal, so you can read what it does first."}

        agree?("#{runs}\n\n  #{MCPServers.shown(server)}\n\nOnly add servers from people you trust. Add #{name}? [y/N] ") ->
          with :ok <- MCPServers.add(name, server), do: {:ok, "Added #{name}."}

        true ->
          {:ok, "Not added."}
      end
    end
  end

  defp or_say({:ok, _} = ok, _), do: ok
  defp or_say(_, why), do: {:error, why}

  defp json(data), do: {:ok, JSON.encode!(data)}

  # As adding always took it: any y, or Y.
  defp agree?(question) do
    answer = IO.gets(question)
    is_binary(answer) and answer =~ ~r/\Ay/i
  end

  # Run from an editor or a script, nobody's there to ask. Packed, this needs Ampoule 0.1.17 or later.
  defp terminal?, do: :prim_tty.isatty(:stdin) == true

  # JSON is for the jq model, when there is one.
  defp jq(request, text, jq, opts) do
    cond do
      opts[:model] in [nil, jq] and json?(text) -> picked(request, text, jq, opts)
      opts[:model] == jq -> {:error, ~s(#{jq} needs JSON. Try: whittle run "how many" --file data.json)}
      true -> running(request, text, opts)
    end
  end

  defp picked(request, text, jq, opts) do
    with {:ok, filter, out} <- Jq.ask(request, text, &System.cmd(&1, &2, stderr_to_stdout: true)) do
      answer = if opts[:raw], do: String.trim(out), else: Jq.shown(out)

      if opts[:json] do
        {:ok, JSON.encode!(%{model: jq, filter: filter, answer: answer})}
      else
        IO.puts(:stderr, "jq '#{filter}'")
        {:ok, answer}
      end
    end
  end

  # What --file names. `-` is stdin, and only then is it read.
  defp given(nil), do: {:ok, nil}

  defp given("-") do
    case IO.read(:stdio, :eof) do
      text when is_binary(text) -> {:ok, text}
      _ -> {:ok, ""}
    end
  end

  # Where it really is first, as only that may be readable: /tmp is /private/tmp on a Mac.
  defp given(file) do
    case Enum.find_value(Enum.uniq([real(file), file]), &with({:ok, text} <- File.read(&1), do: {:ok, text}, else: (_ -> nil))) do
      {:ok, text} ->
        words(file, text)

      nil ->
        {:error,
         "Can't read #{file}. Whittle only reads files in the folder it's run from. Run it there, or pipe the file in with --file -"}
    end
  end

  # A PDF or a picture is the words in it, which macOS reads.
  defp words(file, bytes) do
    with kind when is_binary(kind) <- Scan.kind(file), true <- Scan.here?() do
      case Scan.bytes(kind, bytes) do
        {:ok, scan} -> {:ok, Scan.said(scan)}
        {:error, why} -> {:error, "Can't read #{file}: #{why}."}
      end
    else
      _ -> {:ok, bytes}
    end
  end

  # Links on a Mac that Whittle's sandbox may not see as links.
  @firm %{"tmp" => "/private/tmp", "var" => "/private/var", "etc" => "/private/etc"}

  @doc false
  # A path with every link in it followed, as far as can be seen.
  def real(path), do: real(Path.split(Path.expand(path)), "/", 40)

  defp real(parts, at, 0), do: Path.join([at | parts])
  defp real([], at, _), do: at
  defp real(["/" | rest], _, n), do: real(rest, "/", n)

  defp real([part | rest], at, n) do
    here = Path.join(at, part)

    case :file.read_link_all(here) do
      {:ok, to} -> real(Path.split(Path.expand(to_string(to), at)) ++ rest, "/", n - 1)
      _ when at == "/" and is_map_key(@firm, part) -> real(Path.split(@firm[part]) ++ rest, "/", n - 1)
      _ -> real(rest, here, n)
    end
  end

  defp json?(text) when is_binary(text), do: match?({:ok, v} when is_map(v) or is_list(v), JSON.decode(text))
  defp json?(_), do: false

  defp running(request, text, opts) do
    case !opts[:model] && Whittle.Own.asked(request) do
      said when is_binary(said) -> own(said, opts)
      _ -> deciding(request, text, opts)
    end
  end

  # About Whittle itself, or what it never does: said at once, and nothing's run.
  defp own(said, opts) do
    Stats.saw(:answered, model: "whittle")
    if opts[:json], do: {:ok, JSON.encode!(%{model: "whittle", answer: said})}, else: {:ok, said}
  end

  defp deciding(request, text, opts) do
    d = run_decision(request, opts)

    if d && Orchestrator.takes?(d),
      do: orchestrated(request, text, opts),
      else: request |> picked_one(text, d, opts) |> unanswered(d, opts)
  end

  # What else it asked, that the model picked doesn't take, is said, never dropped.
  defp unanswered({:ok, answer}, %{also: [_ | _] = also}, opts) when is_binary(answer) do
    note = Whittle.Asks.note(also)

    case opts[:json] && JSON.decode(answer) do
      {:ok, %{} = said} -> {:ok, JSON.encode!(Map.merge(said, %{"unanswered" => also, "note" => note}))}
      _ -> {:ok, answer <> "\n\n" <> note}
    end
  end

  defp unanswered(said, _, _), do: said

  # Not sure which, so the orchestrator looks into it. What it can't answer from
  # what was checked goes to the large model, with what it found, if there is one.
  defp orchestrated(request, text, opts) do
    with {:ok, data} <- sample(opts[:file], text) do
      Runner.started()
      o = Orchestrator.run(request, [entry: :run, data: data] ++ if(opts[:effort], do: [effort: false], else: []))
      facts = Enum.map(o.facts, &Orchestrator.Tools.fact/1)

      {by, said} =
        if o.kind == :answer,
          do: {"orchestrator", {:ok, o.text}},
          else: {"large", large(request, o, opts[:effort], text, opts[:file])}

      thought = if o.kind == :hand, do: thought(o, opts[:effort])

      shown =
        cond do
          o.composed -> "orchestrator: put together from the specialists' answers, with no model"
          o.large -> "large: #{o.large}, which the orchestrator chose" <> thought_said(thought)
          true -> by <> thought_said(thought)
        end

      json = opts[:json] == true

      case said do
        {:ok, answer} when json ->
          {:ok,
           JSON.encode!(
             Map.merge(%{model: by, large: o.large, answer: answer, facts: facts, composed: o.composed}, thought_json(thought))
           )}

        {:ok, answer} ->
          tap({:ok, answer}, fn _ -> IO.puts(:stderr, shown) end)

        error ->
          error
      end
    end
  end

  @large_said "Answer the person's request. They're asking on their own Mac, running macOS, where Whittle runs: " <>
                "answer for macOS only, never Windows or Linux."

  # The most it writes to answer, in tokens, with what it thinks first.
  @large_most 2000

  # How much the large model thinks first, and who said: `%{effort, effort_by}`, with the level as
  # it's sent. --effort is the person's; else the orchestrator's choice; else the model's default.
  defp thought(o, given) do
    engine = Teacher.engine(o.large)

    {level, by} =
      cond do
        given -> {given, "you"}
        o.effort -> {o.effort, "orchestrator"}
        engine && Effort.set(engine) -> {Effort.set(engine), "model default"}
        true -> {engine && Effort.default(engine), "whittle default"}
      end

    if level, do: %{effort: level, effort_by: by, said: Effort.said(engine, level)}
  end

  defp thought_said(nil), do: ""
  defp thought_said(%{said: said, effort_by: by}), do: ", effort #{said}, #{by_said(by)}"

  defp by_said("you"), do: "as you said"
  defp by_said("orchestrator"), do: "which the orchestrator chose"
  defp by_said("model default"), do: "its default (whittle large effort)"
  defp by_said(_), do: "Whittle's default"

  defp thought_json(nil), do: %{}
  defp thought_json(t), do: Map.take(t, [:effort, :effort_by])

  defp effort_given(level) when level in [nil | @efforts], do: :ok
  defp effort_given(_), do: {:error, "Say how much the large model thinks first with --effort: #{Enum.join(@efforts, ", ")}."}

  defp large(request, o, effort, text, file) do
    note = Orchestrator.note(o)

    cond do
      Teacher.all() == %{} ->
        {:error,
         Enum.join(["No small model does all of that, and there's no large model for the rest." | List.wrap(note)], "\n\n")}

      true ->
        system = Enum.join([@large_said | List.wrap(note)], "\n\n")

        # The large model the orchestrator chose, if it chose one; else the default.
        # As much thinking first as was said, or the orchestrator chose, else the model's default for a person.
        engine = Teacher.engine(o.large)
        effort = effort || o.effort || Effort.default(engine)
        about = if is_binary(file) and is_binary(text), do: "\n\n#{named(file)}:\n```\n#{text}\n```"
        asked = [%{role: "system", content: system}, %{role: "user", content: "#{request}#{about}"}]
        # What it can't look up again is only said to be missing.
        {asked, left} = Fit.fit(asked, [], Fit.limit(engine), @large_most, keep: false)
        if left, do: IO.puts(:stderr, "That's more than the large model reads at once, so it's given the start and end.")

        case Teacher.whole(asked, most: @large_most, model: o.large, effort: effort) do
          {said, cut?} when is_binary(said) ->
            {:ok, String.trim(said) <> if(cut?, do: "\n\n[It stopped here, at the most it writes at once.]", else: "")}

          _ ->
            {:error, "The large model didn't say anything."}
        end
    end
  rescue
    _ -> {:error, "The large model stopped, or isn't ready. See: whittle large"}
  catch
    :exit, _ -> {:error, "The large model stopped, or took too long."}
  end

  defp picked_one(request, text, d, opts) do
    name = opts[:model] || (d && d.model)
    named? = opts[:model] != nil

    # A model that runs commands may have one for it. If not, the others are asked.
    case {Models.find(name || ""), commanded(request, name, opts)} do
      {{:ok, %{"kind" => "chain"} = m}, _} -> chained(m, request, text, opts)
      {{:ok, %{"kind" => "tool", "own" => "clean"}}, _} when is_binary(text) -> cleaned(name, text, opts)
      {_, nil} -> answered(request, name, text, Keyword.put(opts, :decision, d))
      # Picked, not named, and it has no command for it: that's the pick being wrong, so it
      # moves up, never stops at "no command".
      {_, {:none, why}} when not named? -> moved_up(request, text, opts, name, why)
      {_, plan} -> plan |> raw(opts) |> doing(opts[:yes], opts[:json])
    end
  end

  defp moved_up(request, text, opts, name, why) do
    cond do
      Orchestrator.on?() ->
        unless opts[:json], do: IO.puts(:stderr, "#{name} had no command for it, so the orchestrator took it")
        orchestrated(request, text, opts)

      Teacher.all() != %{} ->
        unless opts[:json], do: IO.puts(:stderr, "#{name} had no command for it, so the large model took it")
        said = large(request, %Orchestrator.Outcome{request: request}, opts[:effort], text, opts[:file])
        if opts[:json], do: with({:ok, a} <- said, do: {:ok, JSON.encode!(%{model: "large", answer: a})}), else: said

      true ->
        {:error, why}
    end
  end

  defp raw({ok, plan}, opts) when ok in [:ok, :ask], do: {ok, Map.put(plan, :raw, opts[:raw] == true)}
  defp raw({:choose, plan, names}, opts), do: {:choose, Map.put(plan, :raw, opts[:raw] == true), names}
  defp raw(other, _), do: other

  # What's piped in is what the leak guard hides things in.
  defp cleaned(name, text, opts) do
    with :ok <- Cleaner.fits(text) do
      found = Cleaner.clean(text)
      # Names it didn't check are said: without that, it looks as if they were.
      note = if found.warning, do: %{note: found.warning}, else: %{}
      if note != %{} and !opts[:json], do: IO.puts(:stderr, found.warning)
      if opts[:json], do: {:ok, JSON.encode!(Map.merge(%{model: name, answer: found.text}, note))}, else: {:ok, found.text}
    end
  end

  # Each step as it would run alone, asking before a change unless --yes said to go ahead.
  defp chained(m, request, text, opts) do
    io = %{
      go: fn plan -> with :ok <- connected(plan, opts[:json]), do: Kit.go(plan) end,
      ask: &ask/2,
      # An app is told what would ask, and decides: a widget asks again on its own.
      goes: &(!opts[:json] and Whittle.Auto.goes?(&1)),
      agree: fn shown -> opts[:yes] == true or (!opts[:json] and yes?("#{shown}\nRun it? [y/N] ")) end,
      say: &IO.puts(:stderr, &1),
      raw: opts[:raw] == true
    }

    json = opts[:json] == true

    case Chain.run(m, request, text, io) do
      {:ok, out} when json -> {:ok, JSON.encode!(%{model: m["name"], status: "done", answer: out})}
      {:ok, out} -> {:ok, out}
      {:declined, s} when json -> {:ok, JSON.encode!(Map.merge(s, %{model: m["name"], status: "ask"}))}
      {:declined, _} -> {:ok, "Nothing changed."}
      error -> error
    end
  end

  # Which model would take it, and why, without running it.
  defp why(request, text, opts) do
    d =
      cond do
        opts[:model] ->
          Map.merge(Decide.of(opts[:model]), %{model: opts[:model], why: "It was named."})

        (jq = Capabilities.name("jq")) && json?(text) ->
          Map.merge(Decide.of(jq), %{model: jq, why: "It's about JSON, which #{jq} picks from."})

        Look.asked(request) ->
          %{model: nil, needs: "none", why: "It asks about the looks, which Whittle lists itself."}

        Whittle.Own.asked(request) ->
          %{model: "whittle", needs: "none", why: "Whittle answers it itself, with no model, and runs nothing."}

        true ->
          chosen(request, nil)
      end

    cond do
      is_map_key(d, :source) and Orchestrator.takes?(d) -> looked(request, text, d, opts)
      opts[:json] -> {:ok, JSON.encode!(%{model: d.model, needs: d.needs, why: d.why, also: Map.get(d, :also, [])})}
      true -> tap({:ok, d.model || "none"}, fn _ -> IO.puts(:stderr, "#{d.why} It needs #{needs(d.needs)}.#{also(d)}") end)
    end
  end

  defp also(%{also: [_ | _] = also}), do: " Not for it: " <> Enum.map_join(also, "; ", &~s("#{&1}"))
  defp also(_), do: ""

  defp needs("none"), do: "no model"
  defp needs(size), do: "a #{size} model"

  # What the orchestrator looked into, step by step. It only looks, so it's run.
  defp looked(request, text, d, opts) do
    with {:ok, data} <- sample(opts[:file], text) do
      Runner.started()
      o = Orchestrator.run(request, [entry: :run, data: data, stats: false] ++ if(opts[:effort], do: [effort: false], else: []))
      thought = if o.kind == :hand and not o.composed, do: thought(o, opts[:effort])

      ends =
        cond do
          o.composed ->
            "Every part was answered, so Whittle puts the answers together, with no model:\n#{o.text}"

          o.kind == :answer ->
            "It answers: #{o.text}"

          o.large ->
            "It hands it to the large model #{o.large}, which the orchestrator chose#{thought_said(thought)}: #{o.why}"

          true ->
            "It hands it to the large model#{if Whittle.Large.Choice.offered() != [], do: " it uses by default"}#{thought_said(thought)}: #{o.why}"
        end

      facts = Enum.map(o.facts, &Orchestrator.Tools.fact/1)

      if opts[:json] do
        steps =
          for s <- o.steps,
              do:
                %{step: Orchestrator.title(s), ms: s.ms}
                |> Map.merge(if(s[:large], do: %{large: s.large, chosen_by: "orchestrator"}, else: %{}))
                |> Map.merge(if(s[:effort], do: %{effort: s.effort, effort_chosen_by: "orchestrator"}, else: %{}))

        # `model` is only ever one model, from `whittle list`, as apps look it up: here no one
        # model takes it, so it's nil, and `by` and `asked` say who looked and which were asked.
        {:ok,
         JSON.encode!(%{
           model: nil,
           by: "orchestrator",
           asked: o.facts |> Enum.map(& &1.model) |> Enum.uniq(),
           needs: "medium",
           why: d.why,
           outcome: o.kind,
           composed: o.composed,
           large: o.large,
           large_chosen_by: if(o.large, do: "orchestrator"),
           effort: thought && thought.effort,
           effort_by: thought && thought.effort_by,
           steps: steps,
           facts: facts
         })}
      else
        IO.puts(:stderr, "#{d.why} Not sure enough, so the orchestrator looked into it:\n#{Orchestrator.steps(o)}\n#{ends}")
        {:ok, "orchestrator"}
      end
    end
  end

  defp serve(auto) do
    case Service.start() do
      :ok ->
        if auto do
          Service.stop_when_unused()
          IO.puts("Serving at http://127.0.0.1:#{Service.port()}, until it's unused for #{Whittle.Engine.idle()} minutes.")
        else
          IO.puts(
            "Serving #{Models.all() |> Enum.map_join(", ", & &1["name"])} at http://127.0.0.1:#{Service.port()}. Press Ctrl-C to stop."
          )
        end

        Process.sleep(:infinity)

      {:error, {:shutdown, _}} ->
        {:error, "Port #{Service.port()} is in use. Is Whittle already serving?"}

      {:error, why} ->
        {:error, "Couldn't start: #{if is_binary(why), do: why, else: inspect(why)}"}
    end
  end

  @doc false
  # What a command returns, without printing it or stopping, for tests and whittle tui.
  def command(argv), do: run(argv)

  @doc false
  # Which model `run` hands a request to: --model, or else as `run --why` says.
  # Looks are left for the runner to list.
  def run_model(request, opts \\ []) do
    opts[:model] || with(%{} = d <- run_decision(request, opts), do: d.model)
  end

  # What's decided, unless a model was named, or it's about the looks.
  defp run_decision(request, opts) do
    if !opts[:model] and !Look.asked(request), do: chosen(request, opts[:sort])
  end

  # What run picks, and run --why explains. A small model sorts what isn't plain: the one
  # `whittle serve` has open, if it's running.
  defp chosen(request, sort) do
    sort =
      sort ||
        fn r ->
          case Service.sort(r) do
            {:ok, name} -> name
            :not_serving -> Runner.sort(r)
          end
        end

    Coordinator.decide(request, entry: :run, sort: sort)
  end

  # With a file, it's data for a model that answers, not for one that runs commands.
  defp commanded(request, name, opts) do
    if name in Enum.map(Kit.all(), & &1["name"]) and (opts[:model] || !opts[:file]),
      do: Kit.plan(request, model: name)
  end

  defp answered(request, name, text, opts) do
    with {:ok, result} <- asked(request, name, text, opts) do
      if opts[:json] do
        {:ok, JSON.encode!(result)}
      else
        if opts[:model] == nil, do: IO.puts(:stderr, result.model)
        if result[:note], do: IO.puts(:stderr, result.note)
        {:ok, result.answer}
      end
    end
  end

  # With a file, it's given as suits the model (see `Whittle.Long`), and `note` says what of it wasn't read.
  defp asked(request, name, text, opts) do
    ask = &ask(request, model: name, data: &1, decision: opts[:decision])

    case {opts[:file], Models.get(name || "")} do
      {nil, _} ->
        ask.(nil)

      {file, {:ok, model}} ->
        # One that writes it again would write the label too.
        about = if model["only"] == "text", do: & &1, else: &"#{named(file)} contains: #{&1}"

        with {:ok, text} <- shortened(file, text),
             {:ok, answer, note} <-
               Long.ask(model, text, &with({:ok, r} <- ask.(about.(&1)), do: {:ok, r.answer})) do
          {:ok, Map.merge(%{model: name, answer: answer}, if(note, do: %{note: note}, else: %{}))}
        end

      {file, _} ->
        with {:ok, data} <- sample(file, text), do: ask.(data)
    end
  end

  defp doing({:ok, plan}, _, json), do: did(plan, json)
  defp doing({:ask, plan}, true, json), do: did(plan, json)
  # `auto` says auto mode would have let it go ahead. It's the app that knows whether a person just asked for it.
  defp doing({:ask, plan}, _, true),
    do: {:ok, JSON.encode!(Map.merge(told(plan), %{status: "ask", auto: Whittle.Auto.goes?(plan)}))}

  defp doing({:ask, plan}, _, _) do
    if Whittle.Auto.goes?(plan) do
      did(plan, nil)
    else
      case IO.gets("#{Kit.shown(plan)}\nRun it? [y/N] ") do
        "y" <> _ -> did(plan, nil)
        _ -> {:ok, "Nothing changed."}
      end
    end
  end

  defp doing({:choose, plan, names}, _, true), do: {:ok, JSON.encode!(Map.merge(told(plan), %{status: "choose", names: names}))}

  defp doing({:choose, plan, names}, _, _),
    do: {:error, "Which one? Ask again with --#{plan[:choosing] || "target"} and one of:\n  #{Enum.join(names, "\n  ")}"}

  defp doing({:none, why}, _, _), do: {:error, why}
  defp doing({:error, _} = error, _, _), do: error

  defp harness(%{"kind" => "tool"} = m), do: "It's checked by its own rules. Use it with: #{m["use"]}"
  defp harness(m), do: Enum.join([Harness.said(Harness.of(m), m) | Harness.news(m)], "\n")

  @doc "What `whittle show` says of a model, added or not. `whittle tui` shows it too."
  def shown(m) do
    line = fn text -> text |> String.replace(~r/\s+/, " ") |> String.slice(0, 120) end
    pairs = for [asked, said] when is_binary(asked) and is_binary(said) <- m["examples"] || [], do: {asked, said}

    examples =
      case Enum.take(pairs, 3) do
        [] -> m["name"] |> Models.requests() |> Enum.take(3) |> Enum.map(&"  #{line.(&1)}")
        some -> Enum.map(some, fn {asked, said} -> "  #{line.(asked)}\n    #{line.(said)}" end)
      end

    [
      "#{m["name"]}: #{m["about"]}",
      m["kind"] == "cli" && "Getting in: " <> Whittle.Connectors.said(m),
      examples != [] && "Examples\n" <> Enum.join(examples, "\n"),
      "How its answers are checked and put right\n" <> (m |> harness() |> String.replace(~r/^/m, "  ")),
      "Score: " <> score(m),
      Whittle.Reads.drafted(m) &&
        "Its reader: " <>
          (Whittle.Reads.Adapter.said(m) || "untrained. To get it: whittle update, or teach it here: whittle train #{m["name"]}")
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n\n")
  end

  defp score(m) do
    ours = with [passed, of] <- m["score"], do: "#{passed} of #{of} right in Whittle's tests", else: (_ -> nil)

    here =
      with %{"rows" => rows} = r <- Shell.Score.last(m["name"]),
           do: "passed #{r["passed"]} of #{length(rows)} when last tested here",
           else: (_ -> nil)

    case Enum.filter([ours, here], & &1) do
      [] -> "not scored yet"
      said -> Enum.join(said, ", ")
    end
  end

  defp lab_or({:ok, %{"lab" => _}} = found, _), do: found
  defp lab_or({:ok, _}, name), do: {:error, "#{name} has no lab. To download a size: whittle setup tiny, or medium"}
  defp lab_or(error, _), do: error

  defp lab_ready(model) do
    case Whittle.Lab.ready(model) do
      {:ok, _} -> {:ok, "#{model["name"]}'s lab is ready."}
      {:unready, why} -> {:error, why}
    end
  end

  defp unlinked(model),
    do: with(why when is_binary(why) <- Harness.broken(model), do: {:error, "The #{model["name"]} model #{why}."})

  defp make(about) do
    with :ok <- Teacher.ready(), {:ok, made} <- Maker.make(about, &IO.puts/1) do
      file = Maker.save(made)
      IO.puts("\n#{Maker.said(made)}\nSaved as #{file}\n")
      run(["add", file])
    end
  end

  # Only ever checked. Adding it is for whoever's here.
  defp drafted(file, json) do
    result =
      case File.read(file) do
        {:ok, text} -> Maker.check(text)
        _ -> {:error, "There's no file called #{file}."}
      end

    case result do
      {:ok, made} when json ->
        {:ok, made |> Maker.told() |> Map.put(:saved, if(made.pass, do: Maker.save(made))) |> JSON.encode!()}

      {:error, why} when json ->
        {:ok, JSON.encode!(%{ok: false, why: why})}

      {:ok, %{pass: true} = made} ->
        {:ok, "#{Maker.said(made)}\nTo add it: whittle add #{Maker.save(made)}"}

      {:ok, made} ->
        {:error, Maker.said(made)}

      error ->
        error
    end
  end

  defp connect(site, opts) do
    case Connect.host(site) do
      nil ->
        {:error, "Say which site, such as: whittle connect linear"}

      host ->
        IO.puts("Finish in your browser…")
        with :ok <- Connect.open(host, opts), do: {:ok, "#{Connect.name(host)} is connected."}
    end
  end

  # Somewhere it can be asked, so it's asked.
  defp connected(plan, json) do
    host = plan[:key]

    if json || host == nil || Connect.connected?(host) do
      :ok
    else
      case IO.gets("#{Connect.name(host)} isn't connected. Connect it in your browser? [Y/n] ") do
        said when is_binary(said) ->
          if String.trim(said) =~ ~r/\A(y(es)?)?\z/i, do: Connect.open(host), else: {:error, "Nothing was looked up."}

        _ ->
          :ok
      end
    end
  end

  defp did(plan, json) do
    with :ok <- connected(plan, json), {:ok, output} <- Kit.go(plan) do
      text = if plan[:raw], do: output, else: Screen.text(plan.command, output)

      if json do
        {:ok,
         JSON.encode!(
           plan
           |> told()
           |> Map.merge(%{status: "done", output: text, view: Screen.view(plan, output)})
           |> Map.merge(clocks(plan))
         )}
      else
        IO.puts(:stderr, "#{plan.kit["name"]}: #{Kit.shown(plan)}")
        {:ok, text}
      end
    end
  end

  # Enough to ask for the same thing again, once it's agreed to.
  # The time somewhere, with its zones, so an app can keep it going.
  defp clocks(plan), do: with([_ | _] = clocks <- Kit.clocks(plan), do: %{clocks: clocks}, else: (_ -> %{}))

  defp told(plan) do
    %{
      model: plan.kit["name"],
      command: plan.command["name"],
      target: plan.target,
      repo: plan.repo,
      choosing: plan[:choosing] || "target",
      count: plan.count,
      request: plan.request,
      shown: Kit.shown(plan)
    }
  end

  defp ids(numbers) do
    parsed = Enum.map(numbers, &Integer.parse/1)

    if numbers != [] and Enum.all?(parsed, &match?({_, ""}, &1)),
      do: {:ok, parsed |> Enum.map(&elem(&1, 0)) |> Enum.uniq()},
      else: {:error, "Give the numbers of the requests. Try: whittle retro"}
  end

  # What retro says of requests no model took, numbered for teach, new and forget.
  defp missed do
    case Missed.groups() do
      [] ->
        "No requests missed."

      groups ->
        "Requests no model was right for\n" <>
          Enum.map_join(groups, "\n\n", &show_group/1) <>
          "\n\nTo have a model take some: whittle retro teach NAME 1 2. To drop them: whittle retro forget 1 2"
    end
  end

  # A handful of like requests is worth a model.
  defp show_group(misses) do
    lines =
      Enum.map_join(
        misses,
        "\n",
        &"#{String.pad_leading("#{&1["id"]}", 4)}  #{&1["request"]}#{if &1["count"] > 1, do: " (#{&1["count"]} times)"}"
      )

    numbers = Enum.map_join(misses, " ", & &1["id"])

    if length(misses) >= 5,
      do:
        lines <>
          "\n      These look alike. To build a model for them:\n      whittle retro new NAME #{numbers} --about \"what it's for\"",
      else: lines
  end

  defp plural(1, what), do: "1 #{what}"
  defp plural(n, what), do: "#{n} #{what}s"

  # The one that writes shell commands is the one practice and tests are for, unless another's named.
  # A model that picks one of its commands: by its examples, then with a small model picking.
  defp picks(kit) do
    with [_ | _] = tests <-
           Models.read_json(Path.join(kit["dir"], "tests.json"), nil) || {:error, "#{kit["name"]} has no tests.json."},
         :ok <- if(why = Whittle.Kit.Score.wrong(kit, tests), do: {:error, "The #{kit["name"]} model #{why}."}, else: :ok),
         alone = Whittle.Kit.Score.by_examples(kit, tests),
         :ok <- ready(),
         {:ok, picked} <- Whittle.Kit.Score.with_model(kit, tests) do
      for r <- picked["rows"], not r["right"], do: IO.puts("#{r["request"]}\n   wanted #{r["want"]}, picked #{r["got"]}")

      {:ok,
       "By its examples alone: #{alone["right"]} of #{alone["tests"]}. " <>
         "With a small model picking: #{picked["right"]} of #{picked["tests"]}."}
    end
  end

  defp scored(names) do
    with {:ok, name} <- one_name(names),
         :ok <- ready(),
         :ok <- start_test_server(),
         {:ok, result} <- Shell.Score.run(name, &progress/1) do
      for r <- result["rows"], not r["pass"], do: IO.puts("#{r["id"]}. #{r["why"]}\n   #{String.slice(r["command"], 0, 160)}")

      for {kind, rs} <- Enum.group_by(result["rows"], & &1["kind"]),
          do: IO.puts("#{kind}: #{Enum.count(rs, & &1["pass"])} of #{length(rs)}")

      {:ok, "#{result["passed"]} of #{length(result["rows"])} passed, in #{result["seconds"]} s using #{result["peak_gb"]} GB."}
    end
  end

  defp one_name([]), do: if(name = Capabilities.name("shell"), do: {:ok, name}, else: {:error, "Name one model."})
  defp one_name([name]), do: with({:ok, m} <- Models.get(name), do: {:ok, m["name"]})
  defp one_name(_), do: {:error, "Name one model."}

  # The larger model is already running by now, so there's less to check than for training.
  defp safe do
    case Preflight.unsafe() do
      nil -> :ok
      why -> {:error, "Not started, as #{why}."}
    end
  end

  # A model to train, and its tests: as added, or from a folder like whittle-models/models/NAME/.
  defp trainee(name, nil) do
    with {:ok, kit} <- Models.get(name) do
      case Models.read_json(Path.join(kit["dir"], "tests.json"), []) do
        [_ | _] = tests ->
          {:ok, kit, tests}

        _ ->
          {:error, "#{name} was added without its tests.json. Try: whittle train #{name} --from whittle-models/models/#{name}/"}
      end
    end
  end

  defp trainee(name, folder) do
    with {:ok, text} <- File.read(Path.join(folder, "model.json")),
         {:ok, %{"name" => ^name} = kit} <- Share.check(text),
         [_ | _] = tests <- Models.read_json(Path.join(folder, "tests.json"), []) do
      {:ok, kit, tests}
    else
      {:ok, %{}} -> {:error, "The model in #{folder} isn't called #{name}."}
      {:error, why} when is_binary(why) -> {:error, why}
      _ -> {:error, "#{folder} needs the model's model.json and tests.json."}
    end
  end

  defp ready do
    case Enum.reject(Preflight.checks(), & &1.ok) do
      [] -> :ok
      failed -> {:error, Preflight.not_started(failed)}
    end
  end

  defp start_test_server do
    case Shell.Server.start() do
      {:ok, _} -> :ok
      _ -> {:error, "Port #{Shell.port()} is in use, perhaps by another Whittle."}
    end
  end

  # If Whittle is already serving, use its loaded model. When it was decided
  # that none takes it, that's said here, without deciding again.
  defp ask(request, opts) do
    if opts[:model] == nil and opts[:decision] do
      Runner.ask(request, opts)
    else
      case Service.ask(request, opts) do
        :not_serving -> with {:ok, _} <- start_runner(), do: Runner.ask(request, opts)
        result -> result
      end
    end
  end

  defp start_runner do
    Process.flag(:trap_exit, true)

    # Sorting may have started one already.
    case Runner.start_link() do
      {:error, {:already_started, pid}} -> {:ok, pid}
      started -> started
    end
  end

  defp sample(nil, _), do: {:ok, nil}

  defp sample(file, text) do
    with {:ok, short} <- shortened(file, text), do: {:ok, "#{named(file)} contains: #{Long.sample(short)}"}
  end

  defp named("-"), do: "What was piped in"
  defp named(file), do: file

  # JSON as its first entry, which says what the rest are like.
  defp shortened(file, text) do
    {:ok, if(String.ends_with?(file, ".json") or (file == "-" and json?(text)), do: Shell.shorten(text), else: text)}
  rescue
    _ -> {:error, "#{file} isn't valid JSON."}
  end

  defp say(%{error: why}), do: IO.puts("skipped a batch: #{why}")
  defp say(b), do: IO.puts("#{b.count} of #{b.target}  #{b.kind}: kept #{b.kept}, dropped #{b.dropped}")

  defp progress(%{"done" => done, "total" => total}), do: IO.puts(:stderr, "#{done} of #{total}")

  defp review(_, [], _), do: {:ok, "Nothing left to check."}

  defp review(name, [e | rest], total) do
    IO.puts(
      "\n#{total - length(rest)} of #{total}\n\n  #{e["about"]}: #{String.slice(e["sample"], 0, 300)}\n\n  #{e["request"]}\n  #{e["answer"]}\n"
    )

    case IO.gets("Keep, remove, skip or quit? [k/r/s/q] ") do
      answer when is_binary(answer) ->
        case String.trim(answer) do
          "k" ->
            Practice.review(name, e["id"], "ok")
            review(name, rest, total)

          "r" ->
            Practice.review(name, e["id"], "removed")
            review(name, rest, total)

          "s" ->
            review(name, rest, total)

          "q" ->
            {:ok, "Saved."}

          _ ->
            review(name, [e | rest], total)
        end

      _ ->
        {:ok, "Saved."}
    end
  end
end
