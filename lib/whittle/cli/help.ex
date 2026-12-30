defmodule Whittle.CLI.Help do
  @moduledoc "What `whittle help` says."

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
                                  So are the length of a film or a recording, and the words in a few frames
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
    whittle tui                   your models, what Whittle did, what it missed, settings, evals, memory, jobs, projects and chat,
                                  a screen each, in the terminal (whittle on its own opens it too). Add, remove and teach
                                  from there, and install what a lab needs, each asked first, with a bar for
                                  long work (? for the keys, q to quit). Clicks and the wheel work too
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
    whittle projects              the projects a chat can be in: each has a brief, folders and what's remembered (--json)
    whittle projects add NAME     make one (change NAME, show NAME, remove NAME; --name NEW renames it)
        --folder DIR              a folder of its own, once for each; chats work in the first
        --brief TEXT              what every chat in it starts with (--brief - reads it from stdin)
    whittle projects import       copy Whittle Assistant's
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
    whittle engine update         move large models to the splash and llama.cpp this Whittle has, after asking
                                  (--yes); asked again, it deletes the versions nothing runs on any more
    whittle engine idle MINUTES   how long a model server stays loaded unused (60 at first; also settings idle)
    whittle engine cache off      don't keep on disk what a large model on splash has read (on again with on)
    whittle engine cache clear    delete what's kept, after asking (--yes)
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
    whittle websearch URL         have it search with your SearXNG (--key-from FILE), not Parallel
                                  (whittle websearch parallel to go back)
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
    whittle orchestrator servers score
                                  the same for your MCP servers, when they have too many tools to show them all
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
    whittle servers import        choose which of those you have in Claude Code to add
    whittle servers login NAME    sign in to a web one in your browser. Whittle asks only to read, where it can tell
                                  (--all asks for all it offers; logout NAME signs out)
    whittle secret add TOKEN --server NAME
                                  save a token for one that takes a token, in your Keychain
    whittle servers test NAME     connect to it and list its tools (servers remove NAME drops it)
  """

  def run(["help"]), do: IO.puts(@help)
  def run(["help", "all"]), do: IO.puts(@help_all)
  def run(["help", "build"]), do: IO.puts(@help_build)
  def run(["help", "settings"]), do: IO.puts(@help_settings)

  def run(["help", command]) do
    case helped(command) do
      [] -> {:error, "There's no command called #{command}. Try: whittle help all"}
      blocks -> {:ok, Enum.join(blocks, "\n")}
    end
  end

  def run(_), do: Whittle.CLI.unknown("help")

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
end
