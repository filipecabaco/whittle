<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="site/assets/brand/wordmark-on-dark.svg">
    <img src="site/assets/brand/wordmark.svg" alt="Whittle" height="44">
  </picture>
</p>

Whittle is a harness for local AI. Its agents are models of every size, tiny to large, each tuned on your Mac for its own job, and they get better as you use them. A request goes to the smallest one that does it: a program, a 0.8B model or a 4B model on your Mac, and the rest to a large model, which Whittle starts when it's wanted. Every answer is checked before you see it, and models run with the network off.

    $ whittle run "what time is 3pm in tokyo in lisbon"
    Tokyo: 15:00, Sat 12 Dec
    Lisbon: 06:00, Sat 12 Dec

It needs macOS on Apple silicon.

## Quick start

For macOS on Apple silicon:

    curl -fsSL https://filipecabaco.github.io/whittle/install.sh | sh

The [script](docs/install.sh) downloads the latest release, checks its SHA-256, and puts `whittle` in `~/.local/bin`. It uses no `sudo` and edits no shell files: if that folder isn't on your PATH, it prints the line to add. `WHITTLE_VERSION=v0.1.0` picks a release, and `WHITTLE_PREFIX=DIR` installs to `DIR/bin`.

It then runs `whittle setup`, which lists what's missing and how big each part is (uv 20 MB, MLX 400 MB, the tiny model 1.7 GB, the medium one 3 GB, and memory's embedding model 350 MB) and asks before each download. Whittle has no models of its own, so setup also recommends the [starter set](#models), added from the shared index as `whittle add` adds any: Enter adds it, `n` adds none, or type the names you want instead. It's the set the index names in its `"starter"`, if it has one, or else Whittle's own, the one below. `whittle setup --yes` agrees to all of it, for scripts, but never to a model's lab: one with a lab runs code on this Mac, so it's only added once someone in a terminal says yes. `whittle check` says what's ready, how many models you've added, and what to run next. Once the starter set is added, a few things work with nothing downloaded:

    whittle run "what time is it in tokyo"
    echo '{"users": [{"name": "Ada"}, {"name": "Lin"}]}' | whittle run "how many users" --file -

`--raw` prints what a model gave as it came, such as the JSON curl got rather than a table, so one model's answer can be piped to the next: `whittle run "get https://api.github.com/repos/filipecabaco/whittle" --raw | whittle run "the stars" --file -`. A text model, and the leak guard, take `--file` too.

To build it yourself instead: `mise exec -- ampoule release` in a clone, which leaves the binary in `_build/prod/ampoule/`. It needs Rust 1.95 or later with `rustup target add wasm32-wasip1-threads`, for the part that reads Markdown.

Then:

    whittle run "name and age as json from: Ana is 30" --why  # which model would take it, and why
    whittle run "what time is 3pm in tokyo in lisbon"         # an answer (--model NAME to choose the model)
    whittle run "/large hello"                                # ask the large model (/large:NAME for one that isn't the default)
    whittle run "fix the failing test" --effort high          # how much the large model thinks first, if it takes it
    whittle run "which docker containers are running"         # runs a command with a model that has one, such as docker
    whittle chat                                              # chat in this folder, with your earlier chats beside it
    whittle list                                              # every model, by what it's for
    whittle show to-json                                      # one model: examples, checks and score
    whittle                                                   # in a terminal: a chat, and your models, stats, settings, evals, memory and jobs (or whittle tui)

`whittle help` lists only the everyday commands:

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

`whittle help all` has the rest, grouped: the everyday commands with all their flags; those the TUI does too, kept as commands for scripts and `--json` (`list`, `show`, `stats`, `retro`, `good`, `bad`, `memory`, `update`); those apps start (`serve`, `mcp`, `acp`, `widget`, `clean`); and pointers to the next two. `whittle settings` shows each setting on one screen, what it is now and the command that changes it: the engine for tiny and medium and how long a server stays loaded, the large models and the default, web search, your folders, the orchestrator and its adapter, `serve specialists` and stats (`--json` for apps); `whittle help settings` lists those commands, which also work as `whittle settings engine idle 30` and so on. `whittle help build` has what builds and shares models: `make`, `guide`, `verify`, `practice`, `review`, `test`, `train`, `share`, `publish`, `search`, `skills`, `models check`, `pin` and `adapter`, and `connector`. `whittle help COMMAND` gives one command's lines, such as `whittle help train`.

## How it picks

Each model says what it needs to run: no model at all (a program such as `date` works it out), a `tiny` model (0.8B), a `medium` one (4B), or the `large` one. Whittle uses the one that needs least. `whittle run "REQUEST" --why` says which, and why:

- What's plain from the words is settled by rules, however long the request.
- A short request that isn't plain is put to the medium model, which takes about half a second. It has to say the same twice.
- Anything else is left to the large model, as a wrong answer costs more than a slow one.

It's the same decision whichever way a request comes in: `whittle run`, `whittle serve`, ACP or MCP. Once a model is decided on, it only goes up a size when it's shown to be wrong: the model at its own size, after any smaller sizes its `ladder` says to try, then the same model at medium, where a program can tell it's wrong, and after that it's left to the large model. Over ACP the large model is told what was tried.

**The orchestrator**, off until you run `whittle orchestrator on` (`off` to stop; `whittle check` shows which). When Whittle isn't sure which model a request is for (only a guess, a short request that's like one model's, or none), the medium model looks into it instead of one model being picked. What was found is labelled: `checked` when a program checked it, `looked up` when a command found it and a model chose which command, and `suggested, not run` for a command a model only wrote, which is never given as an answer here. Whatever's sure (a rule, a learned rule or the sorting model) goes as before. It sees only the last message, so partway through a chat, over ACP or `/v1`, what it found goes to the large model, which has the whole chat. It's Qwen3.5-4B on `mlx_lm.server`, which Whittle starts at port 8089 and stops once unused, as it does the large models, without stopping one; it's told not to think first. It's given a tool for each small model another model may ask, `memory_search` and `hand_to_large`, and calls at most 4 in about 20 seconds. Each specialist is asked as above, so its checks and ladder apply, and only looks: a change, or going online, isn't run. Arguments are checked against each tool's schema first, and one that doesn't fit counts as a failure. It answers itself only from what a program checked; otherwise, and on any doubt, the large model gets the task with what was found, such as `time in Helsinki: It's 13:30 (timezone, checked)`. With two or more large models, `hand_to_large` also says which one. Each is described in a line, made from what's on this Mac: what its recipe says it's for, and its latest `whittle eval` numbers, such as `glimmer: tool calls 42/42, JSON 18/18, refs 48/48, reads ~310 tok/s, writes ~14 tok/s, 19 GB`. Only numbers taken at the effort it answers at count; with none, the newest do, followed by the effort they were taken at, such as `(at xhigh)`. Left out, or naming one that isn't there, it's the default. It only chooses where the default would be used: `whittle run`, ACP when no model is picked for the session, and `/v1` with model `whittle`. A model named by a client is never changed, and over ACP and `/v1` it only chooses on a conversation's first message, so a conversation doesn't switch model partway. With one large model, the tool is as it was. When the large model it may hand to can be told how much to think first (it has effort levels, or runs on `mlx`), `hand_to_large` also takes `effort`, from `none` to `xhigh`: higher for long multi-step code or agent work, lower for short answers. Left out, or off the scale, it's the model's default. It isn't offered where someone said already: `whittle run --effort`, an ACP session's `effort` option, or a `/v1` client's `reasoning_effort`. The adapter's fingerprint is made from the tools without `model` or `effort`, so an adapter taught before still fits, and leaves them out, which means the default; when effort is offered, even with one large model, teaching hands the long tool-heavy requests and the quick ones on at the effort the evals here support for the model that takes them: the lowest whose pass rate is within one failed attempt per suite of the best effort's (the `tools`, `refs` and `json` suites for the long ones, `json` and `refs` for the quick ones). Efforts sent the same way count as one, and only runs that kept their effort count. With fewer than two efforts measured, it's the old guess, `high` and `none`. On this Mac Glimmer at `low` passed 107 of 108 and at `medium` 105 of 108, with 94 tokens an answer against 163, so long tool work is taught at `low`, and `hand_to_large`'s `effort` says why: `glimmer: low for long tool work; low did as well as medium, with 58% of the tokens`. Quick requests go to Qwen there, which has no runs that kept their effort, so they're taught the guess, `none`. `whittle orchestrator` and `whittle check` say where the effort taught came from, and what it's taught from is made again when that changes, as a new eval run may change it. `whittle run --why` shows each step and how long it took, which large model the orchestrator chose, if it chose one, and the effort and who chose it (you, the orchestrator, the model's default or Whittle's); over ACP each is a tool call, and `/v1` adds the facts to the large model's system prompt, answering itself only when a first message is short and every fact was checked. An adapter in `~/.whittle/orchestrator/adapter/` (as `mlx_lm.lora` writes one) is loaded with it once it's there, or else the one shared with the starter set, if it fits the specialists here (see [Sharing](#sharing)); after a new one, `whittle engine stop`. `whittle orchestrator score` compares it with picking one model, on routing requests and on `priv/orchestrator/compound.json`, requests that need two specialists or one and the large model: how many each gets right, and the median and 90th percentile of how long it takes. `--apply` turns it on if it does as well on the first and better on the second. With two or more large models, it also scores which one it hands a task to, on `priv/orchestrator/large.json`: pairs of requests on one topic, one a long coding or agent task with many tool calls, the other a quick rewrite or short answer. The right model is the one here that did best on tool calls for the first, and the one that reads fastest for the second, by their latest evals; without evals that part is skipped, and it says so. It's set against always using the default, and doesn't change whether the orchestrator is turned on. When effort is offered, the same requests say how often the orchestrator's effort (or the model's default, when it leaves it out) is the one taught for that kind, and the tokens and milliseconds an answer took in the evals at the efforts it chose against those taught.

**Identifying each part first**, off until you run `whittle orchestrator identify on` (`off` to stop). A request of several parts is split where it's joined (sentences, then "and", "also", "then", "but" or a comma; a piece too short to ask anything, such as "London" in "the time in Tokyo, London and Lima", stays with the one before, and what's quoted is never split), and each part is voted on: a model's own rules or the learned ones settle a part; else the medium model is asked of each part that asks something. What may be named is every specialist the orchestrator offers, so one added later, such as a maths model, is voted on at once. A part for another specialist, or one that asks for writing or reasoning, leaves the decision unsure, so the orchestrator takes it. Before the medium model is asked, the specialist of each part that was settled is asked, all at once, and what it found is shown to the medium model as if it had asked, so it only fills the gaps; when that answers every part, Whittle composes the answer without the medium model at all. Only what a specialist found is kept: one whose every command changes something isn't asked first, a change or going online is never run and is left to the orchestrator, and so is a part that only points back ("what time is it there") or was only suggested. `whittle run --why` marks those steps "asked first". `whittle orchestrator score` scores it too, as a third way, on the sets above and `priv/orchestrator/parts.json`, about a hundred requests of several parts as people type them (typos, context first, parts only the large model can answer, and maths); with the precision and recall of the specialists that answered, how many answered that weren't wanted, and what identifying alone finds. `--apply` turns it on only if it does as well as the orchestrator alone on routing and better on the compound sets.

**Agents**, off until you run `whittle orchestrator agents on` (`off` to stop); they need the orchestrator on too. In an editor or app, over ACP, a request the orchestrator hands on may be several things to look up, such as three services' rate limits to put in a table. The medium model lists its jobs, and says of each whether it looks something up, changes something, writes or decides, and whether it has to wait for another. Whittle splits the request only when there are 2 to 4 jobs that look something up and wait for nothing; if any changes something, one large model does it all, as before. Each job goes to an agent: a fresh conversation with a large model and the session's tools, but none that writes a file, shows a plan, asks you a question or hands a job on. An agent sees only its own job. The large model then gets what each found and writes the one answer, looking up what's missing itself. Each agent's steps show in the app as `Task (…)`, and what needs your yes is asked one thing at a time; what you always allow for one agent is allowed for all of them. How many run at once depends on what runs the model: up to four on `mlx`, where Qwen answered three requests together in 4.7 s against 12.1 s one by one, and one at a time on the others, as Glimmer with its drafter took longer together on llama.cpp (62.6 s against 50.6 s). When the model that writes takes one at a time and another large model answers several at once, that one's agents do the looking up, such as Qwen's for Glimmer, and it then makes way for the first, so only one large model is ever loaded. That's so only where the default would be used: when you or a client named a model, its own agents do it all, and so they do while a large model is in use by anyone else. To read three of Whittle's own files and compare them, Glimmer on llama.cpp took 281.7 s alone, and 118.0 s and 114.7 s with Qwen's agents; it came to the same conclusion, but left out details it had found itself, as it writes from what the agents say. On splash the same request took Glimmer 105 s and 109.5 s alone, 98.5 s and 108.2 s with Qwen's agents, and 165.7 s with its own, so there agents gain little. Agents aren't always faster: Qwen took 48.1 s alone and 71.6 s with its own. It's only for a chat's first message, with nothing attached, and not for `/large`, `whittle run`, MCP or `/v1`. `whittle orchestrator agents score` asks the medium model about `priv/orchestrator/agents.json`, and says how many it split as it should and how many it left whole.

**Skills.** In an editor or app, over ACP, the large model can read the skills your other agents have: those in `.agents/skills`, `.claude/skills` and `.pi/agent/skills` in the project and in your home folder, and those of the Claude Code plugins you have on, named as Claude Code names them, `plugin:skill`. The app only has to lend its terminal, and nothing is copied or added. Those closest to what the chat started with are listed first. With the orchestrator on, the medium model also chooses the one skill that suits what you asked, if any does, out of the 8 whose words are closest, and then says whether that one really fits. The large model is given it before it starts, as if it had opened it: whole, with the folder it's in, or, for one over 30,000 characters, the start and how to read the rest. It shows in the app as a `Skill NAME` step. A skill the chat has read isn't given again. To choose one yourself, start with its name: `/NAME what you want`, or `/plugin:skill`. That one is always given, with the orchestrator off too. An app whose prompts are its own words can turn the choosing off with `"_meta": {"whittle": {"skills": false}}` in `session/new`. `whittle orchestrator skills score` scores the choice on `priv/orchestrator/skills.json`: 19 of 21 requests that a skill suits got it, and 15 of 15 that none does got none, in about half a second each. Scheduled jobs and small models don't use these: for a small model, see `whittle skill add`.

`whittle orchestrator teach` teaches the medium model an adapter for it, on this Mac. Whittle makes what it's taught from by running the orchestrator itself, with the model's turns written for it, so each conversation is exactly what it's sent: each specialist's own requests (its examples, route examples, requests and tests.json), asked of it as the orchestrator asks, with what it really said, then answered when checked or handed to the large model with what was found; two or three of those in one request, or one and something only the large model does; and requests for none, handed straight on. A change is never run: the conversation stops at the call, as in use. With two or more large models, some requests only a large model does are handed to the one their evals say is right, by name; the rest are handed on without one, to the default. If a large model is ready, it writes other ways to say some, and one is kept only when Whittle's own decision picks the same specialist; the writer never says which it's for. Nothing `whittle orchestrator score` scores on is taught. The worker teaches it LoRA, on what the model says only, one conversation at a time with a batch's gradients added up, so it holds little memory, for at most 90 minutes, and it's scored as `score` does, three ways: deciding as it is today, the medium model untaught, and taught. It's kept in `~/.whittle/orchestrator/adapter/`, and the medium model's server stopped so it's loaded with it, only if taught it does as well on routing and better on compound (`--apply` turns the orchestrator on too); it's used instead of a shared one only if it does at least as well as that one did on both. One that isn't kept is put aside, and `teach --score` scores it again; Ctrl-C keeps nothing half taught. What it's taught from is kept until the specialists change (`--write` makes it again), and once a model's added, removed or taught more with `whittle retro`, Whittle says the adapter is out of date, and so does `whittle check`.

`whittle rules learn` has a model on this Mac propose more `plainly` rules, so more requests are settled before any model is asked. First the default large model (else the medium one) writes requests for each model, and near misses about its topic that are for a coding assistant, which are for none, and everyday requests that are for no helper; each is labelled again, blind, and only those both agree on are kept, in `~/.whittle/decider/data/generated/`, by model, so only a new or changed model is written for again. Then the same model proposes rules for each model, checked as a model's own are. A rule is kept only if it says none of the requests Whittle is scored on, or that were written, that aren't that model's, and at least a few of its own. They're yours, never shared, in `~/.whittle/decider/rules.json` with a hash of each model's `route`, so a changed model drops its own; they settle a request after the model's own `plainly`. `whittle rules` lists them and `whittle rules remove [NAME]` forgets them.

When the medium model can't be asked, Whittle guesses instead; once it has said a request is for none, nothing is guessed. The guess isn't a language model: it compares the request with ones each model is known to handle. Of 40 requests nobody had tuned it on, 20 were for a small model: it sent 15 to the right one and 1 to the wrong one. Of the 20 that needed the large model, it left 18 alone.

## Models

Whittle has no models of its own. Every one is added, the same way, from the shared index, a file or a folder, and checked as it's added: see [What asks first](#what-asks-first). `whittle setup` offers a starter set, which is in [whittle-models](https://github.com/filipecabaco/whittle-models) and listed in its index like any other. Someone upgrading from a Whittle that had them inside is offered them again by `whittle setup`. This is the starter set, from `whittle list` once it's added. `whittle show NAME` gives each one's score, from its own tests.

| For | No model | Tiny | Medium | Large |
| --- | --- | --- | --- | --- |
| Looking things up on this Mac | | `bluetooth`, `docker`, `k8s`, `mac`, `maths`, `schedule`, `timezone` | | |
| Looking things up online | | `curl` | | |
| Saying or sorting a few words | | `emoji`, `namer`, `screen-maker` | `plain`, `triage` | |
| Picking apart or tidying data | | `jq`, `leak-guard` | `to-json` | |
| Writing code | | | `shell-helper` | |

`schedule`, `timezone` and `curl` answer what their rules settle with no model, and a tiny model, trained once and shared with them, reads the rest. `maths` works the same way, but no training is shared for its tiny model yet.

The index has more, for `whittle add`: `git`, `github`, `linear` and `supabase`; two chains, `repo-stats` and `web-summary`; and models that write code with the large model and try it in a lab: `elixir`, `rust`, `swift`, `apple` (SwiftUI and other app code), `sql`, `typescript` and `react` (see [Sharing](#sharing)).

Also: `whittle run "how many" --file data.json` picks things out of JSON with `jq` (`--file -` reads the JSON from stdin). `whittle clean < FILE` hides private things in text before you share it. Both lean on code that's part of Whittle, and work once a model for each is added: `jq` and `leak-guard`. Widgets are made by [Whittle Assistant](https://github.com/filipecabaco/whittle-assistant). Models you add, and everything Whittle writes, are in `~/.whittle`.

Some of the starter set use parts of Whittle that a model can't bring itself: its clock, its scheduler and its calculator, this Mac's readings and controls (volume, sleep, the screen), its curl, and its JSON picker, cleaner and the layouts it gives apps. A model names one in its model.json, such as `"own": "clock"`, and only those on Whittle's list (`lib/whittle/capabilities.ex`) can be named. Whittle, not the model, says which of their commands only look. A model's `route` says how a request finds it: its group, what the sorter is told it's for, with a few requests, and words that leave no doubt, such as `"asks": ["plain words"]`, or `"plainly": [[["what time", "time is it"], ["{place}"]]]`, which settle a request before any model is asked.

## From other tools

Whittle isn't tied to one app. Apps that speak ACP, such as yaah and Zed, run `whittle acp`. Agents such as Claude Code, Pi and opencode use `whittle mcp`.

**MCP.** `whittle mcp` speaks the [Model Context Protocol](https://modelcontextprotocol.io), so any agent that does can hand work to the models on this Mac and spend fewer tokens. `whittle attach mcp` prints how to add it, with a `description` for agents that read one, such as Pi; for Claude Code that's `claude mcp add --scope user whittle -- whittle mcp`. Its tools:

- One for each small model that could answer over MCP, named for it, such as `timezone`, `mac`, `docker`, `jq` or `plain`. Its description starts with what it's for and a few requests it takes, from its model.json, so an agent sees where it fits. It takes `request`, and `data` for those that work on text or JSON. It's left out for a model that always goes online, runs Git or uses an account, such as `curl` and the chains built on it, like `repo-stats`, as that's refused over MCP, and for `large` writers, which `local_agent` takes. The server's instructions list each with a request.
- `small_model` has a small model answer: the time somewhere, this Mac's battery, what Docker's running, text into JSON. Whoever asks is another model, so it only looks: it changes nothing, goes nowhere online, and uses none of your accounts.
- `local_agent` takes a whole task, as `whittle acp` does: a small model if one does it, working in the folder it's given, or else the large model. The large model gets the task's words and nothing else: no folder, no tools, so it only answers. A small model asks you first, through the agent's app, before it changes anything, goes online or runs Git. An app that can't ask you (one without MCP elicitation) gets a no. See [What asks first](#what-asks-first) for the folders it won't work in.
- `calculate` works out a sum exactly with this Mac's `bc`, a program, not a model: `+ - * / ^`, brackets, percentages, `sqrt`, `sin`, `cos`, `atan`, `ln`, `log`, `exp` and `pi`.
- `pick_model` says which model would take a request and what it needs, and `list_models` lists them.
- `expand` reads more of a ref. Any tool's result over 4,000 characters is kept in `~/.whittle/refs.db`, which only you can read, and the agent gets a ref instead: what it is, its size, its outline (sections, a JSON's shape, or a log's error lines) and how it starts, made by a program, so the same result is described the same way every time. `expand` gives back parts of it in its own words: those about a `question`, a `section`, some `lines`, or what a `jq` filter picks out of JSON. Keys are hidden before anything is kept, and a ref nobody has read for 7 days is dropped. `web_fetch` keeps the whole page, not only the first 20,000 characters.
- `eval_brief` gives what `whittle eval make --brief` prints, and `eval_check` checks a suite the agent wrote, given as `suite`, as `--draft` does. It runs only the checks that need no model unless asked with `with_models`, which loads a large model. Neither adds it: the person does, with `whittle eval add`.
- `stop_large_models` stops each large model Whittle started that's loaded, to free its memory; each starts again when it's next asked. The small models, `whittle serve` and servers you run yourself keep running.
- `web_search` searches with [Parallel](https://parallel.ai), or your SearXNG if you've set one with `whittle websearch URL`, and gives up to 10 results, each with its title, address and up to 300 characters of its text. Its address is checked and pinned as a fetch's is.
- `web_fetch` gets a public https page as readable text, at most 20,000 characters, with its title and the address it came from. With `question`, only the paragraphs with the question's words come back, under their headings: the page's own words, nothing written by a model. It has the large model's checks: a GET, nothing on this Mac or a private network, each name looked up and pinned, redirects followed only within the same site, and a page that isn't there is an error. Both are always offered. When this Mac has no network (no interface that's up with an address that isn't link-local), they fail at once instead of waiting for curl to time out.
- `memory_save`, `memory_search`, `memory_recent` and `memory_forget` keep one memory that every agent on this Mac shares: decisions, progress, facts and notes, each tagged with the efforts it's about, and linked to another if it follows on. It's in `~/.whittle/memory.db`, which only you can read, and keys and tokens are hidden before anything is kept. Search finds words even misspelt (SQLite full-text search in three-letter pieces) and, once `whittle setup memory` has downloaded its embedding model (mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ, Apache 2.0, about 350 MB), by meaning: the last token's hidden state, normalized, with the query told it's a question looking for notes and memories embedded as they are. Vectors are made when something's searched, and those another model made are made again. A memory only meaning finds must be close enough (a cosine of at least 0.48, `@similar` in `lib/whittle/memory.ex`), so unrelated ones aren't given just for being nearest. Without it, memories still save and words still find them, and `whittle check` says so. The server's instructions, and the `whittle-memory` skill in `priv/skills/`, tell agents when to use it: search at the start of an effort, save decisions with their reasons, progress at stopping points and facts others need, tag the effort, never save secrets, and forget what's wrong. A token saved with `whittle secret` is never kept either, whatever it looks like, and saving one hides it in the memories there already. `whittle memory` lists the newest, `whittle memory search WORDS` searches, and `whittle memory forget ID` drops one.

Every answer ends with which model gave it and how long it took, such as `(timezone, on this Mac, 3 ms)`, and says the same in `structuredContent` as `model` and `ms`.

**opencode and pi, with Whittle as their model.** `whittle attach opencode` and `whittle attach pi` set them up to use Whittle's large models, with nothing else to sign in to, and add `whittle mcp` for its tools. They show what will change in each file and ask first (`--yes` skips asking). What's there is kept, the old file is copied next to it as `NAME.whittle-backup-TIME`, and `--remove` takes Whittle out again. opencode's is `~/.config/opencode/opencode.json` (`$XDG_CONFIG_HOME`); pi's are `models.json`, `mcp.json` and `settings.json` in `~/.pi/agent` (`$PI_CODING_AGENT_DIR`). Whittle is made their model only if none is picked; otherwise `opencode -m whittle/whittle`, or `pi --provider whittle --model whittle`. Run it again after `whittle large add`, so they list the new one.

They reach the large models through `whittle serve`, which starts on its own when they do: `whittle mcp` starts it, and so does `whittle serve --key`, which pi runs for the key. Started that way, it stops once it's unused for as long as a model server stays loaded (`whittle engine idle`), and `whittle serve stop` stops it sooner. Nothing starts it at login. It answers at `http://127.0.0.1:4748/v1` as OpenAI does: `GET /v1/models` lists each large model and `whittle`, the default, and `POST /v1/chat/completions` is passed on to that model's server, streamed or not, with tools and tool calls as they are. Whittle starts the model if it isn't loaded, and each request keeps it loaded. How much the model thinks first is the request's, if it says (`reasoning_effort`, or `enable_thinking`, as its own field or in `chat_template_kwargs`), sent as that model takes it (see [Engines](#engines)): `none` to Glimmer is `low`. If it doesn't say, the orchestrator may choose, and else it's the model's default, which for Qwen is not to think first, as before. The `x-whittle-effort` header says the level sent. Whittle decides first: the first message of an opencode or pi turn, when it's short, is given to a small model, but only when Whittle is sure which one (a rule, a learned rule or the sorting model, never a guess) and a program checked its answer. A request that insists on a tool, a follow-up, and a side job with instructions of its own and no tools, such as opencode asking for a title, go to the large model. `whittle serve specialists off` stops it (`on` again; `whittle check` shows which). That answer comes back as a chat completion, streamed or not, named for the model, such as `whittle/timezone`, also in the `x-whittle-model` header. Nothing that would change something or go online is run, and anything else goes to the large model as before. A tool's result over 4,000 characters is passed as a ref, as `whittle mcp` gives one, once the model has been called 4 times since or the person has said 2 things since; newer ones are passed whole. It's written the same way every time, so a prompt cache keeps matching. `expand` is added after the client's tools (unless it has its own), and Whittle answers the model's calls to it itself, at most 3 times, before the client gets the answer, streamed as the model writes it. When the model calls `expand` and the client's tools together, the client gets only its own. Replaying the agent sessions recorded on one Mac with `priv/bench/refs_replay.exs`, counting calls saved about a third of what was sent, and counting what the person said about a tenth. Every request needs the key in `~/.whittle/serve-key`, as `Authorization: Bearer KEY`. It isn't copied into their files: opencode reads it with `{file:~/.whittle/serve-key}`, and pi runs `whittle serve --key`.

**ACP.** `whittle acp` speaks the [Agent Client Protocol](https://agentclientprotocol.com) over stdin and stdout, so an editor or app that does too can use Whittle as an agent. In Zed's settings, for example:

    "agent_servers": {"Whittle": {"type": "custom", "command": "/full/path/to/whittle", "args": ["acp"]}}

Each prompt goes to the smallest model that would do. Look-ups answer straight away, and a change is sent as a permission request that only runs if it's allowed, so check that the app asks you. `/NAME` with a skill's name has the large model use that skill. Small models have no `/` name: ask in your own words. The app is told what can follow a `/` as the session opens, and again once the skills are found; each says in `_meta.whittle.kind` whether it's `large` or a `skill`. What no small model does goes to the large model. The app's model picker chooses which large model, `/large` sends anything to it, and `/large:NAME` sends one prompt to another. It's given what was said earlier in the session, any files attached, and what the app adds to the system prompt, and its answer streams back. Chats are kept, and the app can open them again.

**Long text and long chats.** Nothing is cut without saying so.

- A small model that writes text again (`plain`) gets a long file in parts of up to 3,000 characters, up to 12 of them. One that writes a command gets the start, as the command runs on the whole file. Any other gets a file whole up to 8,000 characters (200,000 for a `medium` or `large` one), then its start and end, and Whittle says how many characters in the middle weren't read.
- A chat with a large model is kept within what the model reads: all the model's made for, or as much of that as this Mac's memory holds. Whittle sets no limit of its own: it asks the server, so Glimmer on splash reads 1,048,576 tokens on a Mac with 48 GB. For one on MLX, whose server doesn't say, it's what the model says it's made for, as far as half the memory holds it. A server you run that doesn't say is taken to read 32,768. A long read takes minutes the first time (Glimmer took 117 s for 58,000 tokens on splash 1.9.0), and what follows in the same chat is quick, as the server keeps what it has read. Old tool results go first, then the oldest turns, then the middle of a message that's too long on its own. Each is kept as a ref, which the model can search with `expand`, and your editor shows what was left out as a thought. If the server still says it's too long, Whittle asks once more with less.
- An answer that stops at the most a model may write says so, and ACP gets `max_tokens`. A tool call in one isn't run.

**Trying a command first.** When `shell-helper` writes a `jq` command about a file you gave it (`whittle run --file`, or attached in an app), Whittle runs it on a copy of the file first, in a sandbox with no network. If it prints an array where you asked for one per line, or the other way round, or JSON for plain text, Whittle puts that right itself. If it fails, the model is told why and writes it once more. You're told when it's a second try, and when it still looks wrong. That it runs doesn't mean it's right. `curl` commands are never tried, as they could change something or go online.

**PDFs and pictures.** On a Mac, the words in them are read by macOS itself, with nothing to download: a PDF's own text, and text recognition for a picture or a scanned page. Which it is goes by the file's ending or type. "What does this say", "copy the text" and the like, asked of a picture in the chat, are answered with those words and no model, in about half a second. Anything else about a picture goes to the large model, which is shown it if it sees images (PNG and JPEG), and is given only the words, and told so, if it doesn't. macOS says how sure it is of each line: when it isn't sure of one, a model that sees is shown the picture instead, and without one Whittle says which lines to check. It can be sure and wrong about very small text. A file the app links to is read in the app's terminal, only in the session's folders, and there and in one the app embeds, a picture is only ever its words. The large model's `read_file` reads them the same way. Up to 200 pages of a PDF are read, and up to 10 scanned ones; Whittle says when it stopped short. `whittle run "copy the text" --file scan.pdf` does it too (`lib/whittle/scan.ex`).

**What a file is, first.** Before a model is picked, Whittle works out what each file is, with no model: its kind, its size, how many lines or pages it has, what's in a zip archive, and how long a film or a recording is (`lib/whittle/file_facts.ex`). Of a film it also reads the words in 4 frames, which takes about 4 seconds; it doesn't hear what's said. That can send the request to the large model at once: for a film or recording, a file nobody here can read, a picture given with `--file` when the large model sees, or more text than the small model reads. The large model is given what was found with the request, and the frames if it sees. The orchestrator is told what each file is too. A film has to be a file or a link to one, not piped or embedded.

The large model works through what the app lends it. Whittle itself writes nothing, and runs only what uses a [saved token](#tokens-for-commands). Its tools:

- `read_file`, `list_files`, `search` and `skill` read, and go ahead.
- `write_file`, `edit_file` (one edit or several) and `run_command` ask you first, through the app, or only when they could lose something in [auto mode](#auto-mode).
- `web_fetch` asks once for each site, and `web_search` for each search. Searches go to Parallel's search for agents, which is free for personal use and needs no account. It gets the query and your Mac's address, and [its terms](https://parallel.ai/customer-terms) let it train on what it's sent. To keep searches away from it, `whittle websearch URL` points them at your SearXNG (`--key-from FILE` if it wants a key, `whittle websearch parallel` to go back).
- Searches are kept within reason, whichever engine they go to. One that fails because the connection dropped or the service was busy is tried twice more, after 1 second and then 3 (once more if it took too long); one that's refused isn't. The same search within 15 minutes gets the answer it had, and nothing is sent. The large model can make 10 searches for one request, its sub-agents' included, and everything on this Mac together 30 a minute and 300 a day, half a second apart. If the service still says it's had enough, nobody searches for 20 seconds. At any of these, the model is told to answer from what it has. The counts, and what the last 15 minutes' searches found, are in `~/.whittle/searches.db`, which only you can read; each new search clears what's older.
- `run_command` with `secrets`, and `web_request`, use a token you saved, by its name. They're only there once you've saved one: see [Tokens for commands](#tokens-for-commands).
- `update_plan` shows a plan, `question` asks you something, `specialist` hands a narrow step to one of Whittle's small models, which goes up a size as above and says who answered and whether a program checked it (`small_model` is another name for it), and `task` hands a job to a helper with the same tools.
- `memory_search` and `memory_recent` read the shared memory and go ahead; `memory_save` and `memory_forget` ask you first. The effort is the name of the session's repository or folder, unless the model names one or the app opened the session with `"_meta": {"whittle": {"effort": "NAME"}}` (`""` for none). An app that keeps its own chats can add `"listed": false`, and Whittle leaves the session out of `session/list` and the terminal's list. A `task` helper can only search. The large model is told when to use it, as MCP agents are.
- `jobs` lists the [scheduled jobs](#scheduled-jobs) and goes ahead; `job_set` sets one, and asks you first, with all it does.
- MCP servers' tools: yours (below), and the app's web ones. Those that don't say they only read ask first. A picture one gives, such as a browser's screenshot, goes to the app with its step, and a large model that sees is shown it; one that doesn't is given the words in it. PNG, JPEG, GIF and WebP, up to 10 MB each. After several, the model has only the latest, and is told the others were left out. They aren't kept with the chat, nor in the memory or the stats.

Paths stay in the session's folders.

**Your MCP servers.** Add one once and every `whittle acp` session has its tools, whatever the app:

    whittle servers add docs https://example.com/mcp
    whittle servers add files -- npx -y @modelcontextprotocol/server-filesystem ~/notes
    whittle servers
    whittle servers import                        # choose from those you have in Claude Code
    whittle servers login docs                    # sign in to a web one, in your browser
    whittle secret add DOCS_TOKEN --server files  # or save a token for one that takes a token
    whittle servers test files
    whittle servers remove files

A server given as a program runs on your Mac, as you, while a session uses it. So `add` shows what it would run and asks first, and only your list can make Whittle start one: a program an app or a model names is left out. No keys go in the list, so a command or address with one in it is turned down.

`import` shows each server you have in Claude Code for all your projects, and asks about each. Settings and headers that may be keys aren't copied: it says what they're called, so you can save them. Servers in one project's `.mcp.json`, those a plugin brings and those that use SSE aren't offered.

`login` signs in with OAuth and PKCE, as the [MCP spec](https://modelcontextprotocol.io/specification/2025-11-25/basic/authorization) says, to servers that let an app register itself without a secret. It says where you'll sign in and what it asks for before your browser opens, and leaves out what looks like more than reading, unless you add `--all` or the server says it's needed. What it's given only works at that server, and is kept in your Keychain, along with where the next one comes from. `whittle servers logout NAME`, or removing the server, signs out.

A token saved with `--server` is sent to a web server in its `Authorization` header (or `--header NAME`), and given to a program in its environment under its name. It's only for that server exactly as it is when you agree: with another address or command under that name, it isn't given until you allow it again. It's hidden in what the server says back. A program that has a token can do what it likes with it.

The large model is told which servers there are, what their tools are called, and which couldn't be connected and why. When your servers have few tools (up to 6,000 bytes of descriptions), each is offered as a tool of its own. With more, that would take up much of what a local model can read, so it has two instead: `mcp_tools` says how a server's tools are used, and `mcp_call` uses one, which asks about that one tool. With the orchestrator on, the medium model chooses the server a request is for, if any, before it asks a specialist, so "what's assigned to me?" goes to your issue tracker and not to a small model that knows nothing of it. `whittle orchestrator servers score` scores that on `priv/orchestrator/servers.json`: 21 of 21 requests that a server suits got it, and 19 of 23 that none does got none, in about a quarter of a second each. One chosen without need only costs the large model some reading. Scheduled jobs don't have your servers, and an app can leave them out of a session with `"_meta": {"whittle": {"servers": false}}` in `session/new`.

**yaah** speaks ACP: add `whittle acp` as an agent. What it adds to the system prompt, such as its guide to its UI tools, goes to the large model, and so do its files, terminal and MCP tools, asking you first.

An app keeps `whittle acp` running while it's open, so it goes on as the version it started as, even once you update Whittle. When a newer one has been installed, its next answer in each chat starts by saying so: restart the agent (a new chat, or reopen the app) to use the newer one.

`whittle serve` listens at 127.0.0.1:4748 for apps and other programs on this Mac: `GET /models`, `POST /ask` and `POST /sort`. Anyone on this Mac can reach it, so it answers only requests that carry the key in `~/.whittle/serve-key` in an `x-whittle-key` header. Whittle reads it, and apps ask through Whittle.

### For apps

Whittle is only the harness: installing it installs no apps. Apps built on it use only its public interfaces: ACP, MCP, `whittle serve`, and these commands, which are stable for apps. Each prints JSON, or plain text where it says so; fields may be added, but none is renamed or removed.

- `whittle run --json [--model NAME] [--file FILE] [--command NAME --target T --repo R] -- REQUEST`: a model's answer is `{model, answer}`, with no `status`, and a `note` when some of the file wasn't read or checked. A chain's is `{model, status: "done", answer}`, or `{model, status: "ask", step, shown}` when a step would change something; run it again with `--yes`. A command gives `status`: `done` (with `output`, and `view`, rows to show, or null), `ask` (it would change something: `shown` says what; run it again with `--yes`) or `choose` (one of `names`, for `choosing`), with `model`, `command`, `request` and `shown`. If it fails, it exits non-zero with the reason on stderr. Text after `--` is never taken as an option. The time now somewhere also has `clocks: [{name, zone}]`, so an app can keep it going.
- `whittle run --why --json -- REQUEST`: which model would take it, without running it: `{model, why, needs, also, plain}`. `plain` is false when it was only a small model's guess, not settled by the words themselves. A guess sees only that one message, so an app partway through a chat with the large model should leave it to that. `model` is only ever a name from `whittle list`, or null when no one model takes it. When the orchestrator looked into it, `model` is null, `by` is `"orchestrator"` and `asked` lists the models it asked; `large` is the large model it chose, with `large_chosen_by` `"orchestrator"`, or null for the default.
- `whittle list --json`: every model, as `{name, about, kind, draft, access, needs, score, adapter, group, removable, example}`. `whittle remove NAME` only takes a `removable` one, and `example` is a request it takes, or null.
- `whittle check --json`: `{version, sections: [{title, items: [{name, ok, detail, next}]}], loaded: [{port, name, idle, left}]}`, `idle` and `left` in seconds.
- `whittle settings --rows --json`: every value of `settings --json`, and `rows`, one for each setting with what it does: `{key, name, kind, on, value, current, options, about, command}`. `kind` is `toggle`, `choose` or `fixed`.
- `whittle large --json`: `{models: [{name, default, what, level, set, levels}], recipes: [{name, about}], efforts}`.
- `whittle search --json [WORDS]`: the shared models, as `[{name, about, author, kind, readable, added}]`.
- `whittle add NAME --json`: what adding a shared model would do, as `{name, about, question, lab, agree, added}`, without adding it. Show a person `about` and `question`, and only if they say yes run `whittle add NAME --agree AGREE`, which adds exactly what was shown. A model with a lab is only added in a terminal.
- `whittle rules --json`: `{rules: [{model, count, said}]}`. `whittle memory --json` and `whittle memory search --json WORDS`: `{memories: [{id, kind, text, efforts, source, updated, link}]}`.
- `whittle stats --json`: the last 7 days, with the latest requests and their steps.
- `whittle stats sessions --json`: the latest sessions, as `[{id, request, at, last_at, via, client, title, asked, ms, failed, calls, tools, agents, tokens_in, tokens_out, times}]`, where `times` is how often a request asked on its own was asked, as a widget that refreshes does. `whittle stats session ID --json`: one of them, by its `id` or the number of any request in it, with its `requests`. Each has its `rows` to draw against its `ms`, as `{n, parent, depth, kind, label, model, tool, effort, start_ms, ms, wait_ms, tokens_in, tokens_out, tokens_cached, outcome, error, calls, tools, last}`, `placed`, false when only their order is known, and `hints`, `[{what, says}]`.
- `whittle clean --json`, with the text on stdin: `{text, hidden, warning}`, with private things replaced by labels such as `[EMAIL 1]`, and how many of each kind were hidden.
- `whittle retro --json`: `{missed}`, the numbered requests no model was right for. `whittle retro teach NAME N...`, `retro new NAME N... --about "..."` and `retro forget N...` act on them, printing a line of text.

## Engines

Small models run on MLX, through Whittle's own Python, unless you say otherwise. `whittle engine` says what runs tiny and medium, and `whittle engine SIZE KIND [MODEL]` moves one to `mlx`, `llama.cpp`, `splash` or `openai`:

    whittle engine tiny llama.cpp unsloth/Qwen3.5-0.8B-GGUF:Q8_0
    whittle engine medium llama.cpp unsloth/Qwen3.5-4B-GGUF:Q4_K_M
    whittle engine tiny openai qwen3.5:0.8b --at http://localhost:11434/v1
    whittle engine tiny mlx

Large models take what no small model does, in `whittle acp`, `local_agent` and `whittle serve`, and write practice examples, build models and run the `large` ones. There are none until you add one. The first you add is the default.

`whittle large add glimmer` installs one from a recipe in the shared index, here Muse Glimmer 1.5 30B. It checks the Mac has the memory, the disk space and Apple silicon, says what it will download and asks once (`--yes` agrees). Then it downloads Whittle's own llama.cpp (build b13468, pinned in Whittle with its SHA-256, into `~/.whittle/llama.cpp/`) and the model's files from Hugging Face, pinned to a commit, into `~/.whittle/large/NAME/`. Each file is checked by size and SHA-256 before it's used, and one that isn't right is deleted. A download that stops carries on from where it was. A recipe is only data: its files, the least context to give it, its drafter and its sampling, which Whittle turns into llama-server's flags itself. One with a `vision` file has a model that sees images: `whittle acp` then says it takes them (PNG and JPEG), and passes them on. If you installed the model before its recipe had one, `whittle large add NAME` again downloads only that.

A recipe can say `"runtime": "splash"` instead. Then Whittle downloads its own splash (1.9.3, pinned the same way, into `~/.whittle/splash/`) and runs the same GGUF on it, with splash's own drafter: a folder of BF16 weights, often from another repository, which the recipe pins by commit and checks file by file into `~/.whittle/large/NAME/draft/`. Splash takes no `speculative` or `min_build`. On an M5 Pro with 48 GB, Glimmer's GGUF from `whittle eval` (each case 3 times) read at 720 tok/s on splash 1.9.0 and 337 on llama.cpp b13468 (8K tokens), wrote at 53 tok/s against 26, and passed 108 of 108 on both (107 on a second splash run, where it looked into a ref once more than it needed to). With its vision file it read every word in a picture of a window of Whittle Assistant, in 9.2 s, and wrote three answers at once in 18.4 s, against 39.8 s one after another. llama.cpp b13468 can't load that file, so Glimmer sees images only on splash. Splash 1.9.0 ran none of the small Qwen3.5 models (0.8B, 4B or 9B), so it's only for large ones. The first start on a Mac takes a minute more, while splash measures the Neural Engine once. Or name a model you have:

    whittle large                                                  # the large models, which is the default, and the recipes
    whittle large add glimmer                                      # from its recipe: about 16.4 GiB, needs 32 GB of memory
    whittle large add qwen mlx mlx-community/Qwen3.5-9B-MLX-4bit   # or llama.cpp, splash or openai; --port N
    whittle large add mine openai MODEL --at http://localhost:8080/v1 --key-from FILE
    whittle large default qwen
    whittle large effort glimmer high                              # how much it thinks first (default undoes it)
    whittle large remove mine

Whittle starts `mlx` (`mlx_lm.server`), `llama.cpp` and `splash` itself when they're wanted, offline, in a sandbox that lets them listen on this Mac and reach nothing (`priv/engine/serve.sh`). They're someone else's programs, so the sandbox also keeps them from your secrets: each starts with an empty environment plus its key and the few settings Whittle gives it, so no token in your shell reaches it, and it can't read `.env` files anywhere, your shell's startup files, `~/.ssh`, `~/.aws`, `gh`'s and other credentials, `.pem` and similar key files, or the keychains. In `~/.whittle` it reads only the models, adapters and runtimes it runs, never the keys, and writes nothing; nor can it write to your shell's startup files or `~/Library/LaunchAgents`. Whittle leaves them loaded for any later Whittle of yours to use, past the one that started them, until nobody has used one for an hour (`whittle engine idle MINUTES` changes that; `whittle engine stop` stops them now; `whittle check` shows which are loaded and for how long). Each judges that itself, by its own log, so it needs no Whittle running, and nothing keeps it past a restart. A large model whose settings you've changed, such as with a new vision file, is started again the next time it's wanted, unless something else is using it. You can add several, and the orchestrator can choose between them (see [How it picks](#how-it-picks)); a model from a recipe keeps the recipe in its folder, so what it's for is known offline (one installed before that gets it the next time `whittle large` reads the index). Only one large model it starts runs at a time: starting another stops the last once it's finished answering and nobody holds it, as an ACP turn, a sub-agent's task or a `/v1` request does while it runs. If that takes more than two minutes, the new one isn't started, and Whittle says why. Anyone on this Mac can listen on its own addresses, so llama.cpp and splash get a key from `~/.whittle/engine-key`, which only you can read, passed in the server's environment, never its command line, where `ps` would show it. If something at that port answers without the key, someone else got there first: Whittle sends it nothing and says so. `mlx_lm.server` takes no key, so Whittle only uses one that a Whittle of yours started. `openai` is any server you run behind an OpenAI-style address on this Mac, such as Ollama, LM Studio or vLLM, and Whittle never stops it; if it wants a key, `--key-from FILE` says where it is. A trained model, and a model made from something else, always runs on MLX, the only one that trains. A server that won't say how likely each answer is, as splash won't, still sorts, but sure of nothing.

### How much a large model thinks first

Effort is one scale for every large model: `none`, `low`, `medium`, `high`, `xhigh`. How it's sent depends on the model. A recipe can say which levels its model has, such as Glimmer's `"effort": {"levels": ["low", "medium", "high", "xhigh"], "default": "xhigh", "send": "reasoning_effort"}`: that model is sent `reasoning_effort`, as the request's own field and in `chat_template_kwargs`, and a level it doesn't have goes as the nearest it has, the lower on a tie, so `none` is its lowest. A model on `mlx`, such as Qwen, only thinks or doesn't: `none` turns `enable_thinking` off, anything else on. Any other is sent `enable_thinking` the same way and `reasoning_effort` as given, unless it's `none`.

Glimmer pays no attention to `enable_thinking` and thinks at `xhigh` unless told otherwise, so until now it always did. One short arithmetic question on it (llama.cpp b13468, Whittle's flags), each answered right: nothing sent, 272 tokens in 10.7 s; `enable_thinking` false, 405 tokens in 14.8 s; `low`, 64 tokens in 3.0 s; `medium`, 298 tokens in 12.2 s; `xhigh`, 379 tokens in 14.0 s.

Whittle's own work, such as writing practice examples, building models, `whittle eval make` and the examples `whittle rules learn` writes, asks for the lowest. Answering you or an agent (`whittle run`, ACP and `/v1`) uses the model's default: the one set with `whittle large effort NAME LEVEL`, kept on its entry in `~/.whittle/engines.json`, or else `medium` for a model with levels and `none` for the rest. `whittle large`, `whittle settings` (and `--json`) and the TUI's settings show it, and the TUI chooses it for the default large model. Per request, `whittle run --effort LEVEL`, the ACP session's `effort` option, or a `/v1` client's `reasoning_effort` or `enable_thinking` say how much, and that's never changed; otherwise the orchestrator may choose (see [How it picks](#how-it-picks)). A model installed before its recipe had levels gets them the next time `whittle large` reads the index.

### Comparing large models

`whittle eval NAME` scores a large model on this Mac, so two can be compared on the same cases:

    whittle eval qwen --cold                # every suite, each case 3 times
    whittle eval glimmer --suite tools,refs --repeat 5
    whittle eval compare qwen glimmer       # the latest run of each, side by side
    whittle eval                            # the latest runs

The suites are in `priv/evals/`, and each case is checked by rule, never by another model. `speed` measures how long it takes to load (with `--cold`, which stops it first if Whittle started it), reading about 2K, 8K and 32K tokens of Whittle's own files, writing 400 tokens, the time to the first token, and the most memory its server took. llama.cpp's own `timings` are used where it gives them, and it's told not to cache what it read; otherwise the stream is timed. `tools` has 14 cases: the right tool with the right arguments, none when none is needed, asking when something it needs isn't known, a second step after a result, and two calls at once. `refs` gives results as Whittle's refs, with the real `expand` tool, and checks that it expands to find what only the result has, answers from the ref when the ref says enough, and, in a loop that answers its `expand` calls, gets the fact right. `json` asks for JSON of a given shape. Each case is asked as its server samples by default (`--temperature T` to set it), at the model's default effort, as it answers a person (`--effort LEVEL` to set it). The effort is kept with the run and shown beside it in `whittle eval` and `compare`, which says when two runs thought at different efforts. Runs from before don't say. A run also keeps a checksum of each case it asked, with its tools and documents, so `compare` says when a suite changed between two runs, and then totals only the cases that were the same in both. For runs from before that, it says it can't know. Runs are kept in `~/.whittle/evals.db`, with the Mac's chip, memory and macOS version; `--json` on any of them is for other programs.

`whittle eval make` has a large model write a suite of your own, for a skill, a small model or something you describe, so the tests aren't written by whoever wrote the skill:

    whittle eval make --skill iso-dates --writer glimmer   # 8 cases, checked and tried first
    whittle eval qwen --suite iso-dates --skill iso-dates  # each case without the skill, then with it
    whittle eval suites                                    # Whittle's suites and yours

Before you're asked to keep it, the suite must load, each call it expects must be to a tool the case offers with arguments that tool has, and no answer may be one a reply could copy from the question. The writer is told what's wrong and tries twice more. Then the reference large model (the writer, unless `--reference` says) is asked each case once, given the skill if it's a skill's: a case it fails is dropped, and each case says whether it passed without the skill too. The smallest other large model is asked as well, and a case it also passes is marked as telling you little. Yours are kept in `~/.whittle/evals/`, and `--suite` finds them there first. Each one kept adds a line to `~/.whittle/evals/made.jsonl`, with the writer's prompt, the suite and how the checks went, which a medium model will be taught to write suites from.

You can add suites someone else wrote, and any other model or agent can write one:

    whittle eval make --brief                     # the format and what the checks refuse, for an agent
    whittle eval make --draft dates.json --json   # every check, and what to put right; nothing is added
    whittle eval add dates.json                   # checked, shown, and added once you say yes
    whittle eval search dates                     # suites people have shared
    whittle eval add dates                        # one of those, from the index
    whittle eval remove dates

The brief is `priv/evals/BRIEF.md`, with the format filled in from the rules the checker has, so it can't drift from them. `--draft` runs every check a made suite gets: it loads, its tools and calls agree, no answer is in its question, it has no keys, then the reference large model (the default, or `--reference`) is asked each case once, and the smallest other one too. With `--json` it gives `{ok, name, cases, problems, dropped, trivial, skipped}`, each problem with its `case`, its `check` (`format`, `tools`, `leaks`, `secrets`, `name`, `solvable`) and `why`. `whittle eval add` runs only the checks that need no model, and says the others weren't run; `--yes` adds without asking. A suite can't be called as one of Whittle's own (speed, tools, refs, json), and one with the same name as yours replaces it once you say so. `whittle eval suites` says where each of yours came from: made here, added from a file, or from the index. Each suite added, refused or checked as a draft adds a line to `made.jsonl` too, with `by` (`file`, `index` or `agent`, or the large model that made it) and whether it was kept, so what's taught later isn't only the large model's own.

## What asks first

A person agrees to connecting an account, and to anything that could lose something. Another model can't agree for them. The rest goes ahead in [auto mode](#auto-mode), which is on at first; what follows is what asks with it off.

- Looking runs straight away, so it must change nothing. Anything else asks first, each time, unless Whittle knows it's harmless. Adding a model shows every command it has. Models can only use `git`, `gh`, `docker`, `kubectl`, `orb`, `supabase` and `curl` (to get an https address), with `jq` to pick out what matters, and the parts of Whittle on its list in `lib/whittle/capabilities.ex`.
- `small_model`, and each model's own tool, over MCP, only looks. `web_search` and `web_fetch` go online, and are always offered.
- `local_agent` asks before using a model that can go online, use your accounts or run programs in the folder: one that uses Whittle's curl, and any that runs other commands, such as `git`, `github`, `linear` or `supabase`. One that only reads this Mac, uses its clock, scheduler, calculator or controls, or runs Docker or Kubernetes here only needs this Mac, as `mac`, `bluetooth`, `docker`, `k8s`, `maths`, `timezone` and `schedule` do.
- `local_agent` won't work in `/`, your home folder or any folder above it, hidden folders in your home (such as `~/.ssh`), or `~/Library`. Links are followed first, so the folder it shows you is where it works.
- Over ACP, the large model's reads in the session's folders go ahead. Writes, edits, commands, MCP tools that don't say they only read, web fetches (for each site) and web searches are put to you by the app: once, always for that tool in this session, or no. A no is told to the model, which carries on without it. Paths outside the session's folders, in hidden folders such as `.git`, or in `~/Library` are refused, with links and `..` followed first.
- Whittle only looks for Git repositories in the folders you name: `whittle folders ~/code`.
- A repository's own settings can have Git run programs. Every Git command Whittle runs switches those off: `-c core.fsmonitor=false -c core.pager=cat -c diff.external= -c core.hooksPath=/dev/null`, with `GIT_CONFIG_NOSYSTEM=1` where Whittle runs it. With `diff.external` empty, a plain `git diff` fails rather than run something, so a model's diff needs `--no-ext-diff`.

### Auto mode

**Auto mode**, on unless you run `whittle auto off` (`on` to go back), lets commands and changes go ahead without asking, in `whittle run` and in every app that uses `whittle acp`. These still ask, and say why:

- deleting, or writing over a file that's there (`edit_file` goes ahead, `write_file` over a file doesn't)
- throwing away work in Git: `reset --hard`, `clean`, a forced push, deleting a branch
- dropping data, containers or what's running elsewhere, and publishing or deploying
- `sudo`, stopping programs, and changing how this Mac works
- running what was just downloaded, and reading keys or passwords
- giving a [saved token](#tokens-for-commands) to a program or site it isn't for
- an MCP tool whose server says it may delete or overwrite things, or doesn't say, and connecting an account, which always asks

Whittle reads each command as a shell would, through quotes, `&&`, `$(…)`, `sh -c`, `xargs` and `find -exec`, and asks when it can't tell what one does. Python or JavaScript given on the line can read files and write new ones that it names. Writing over a file in `/tmp` goes ahead. It reads the command, not what the command runs: `make clean`, or a script, can delete files, and those go ahead. It's a guard against accidents, not a sandbox. An app can say that nobody just asked for a session, and then auto mode isn't used: Whittle Assistant does for widgets that refresh themselves.

## Scheduled jobs

Ask for something later, or again and again, and macOS's own scheduler does it, so nothing of Whittle's has to keep running:

    whittle run "remind me in 20 minutes to stretch"
    whittle jobs add "every weekday at 9" "how many PRs do I have open"
    whittle jobs add "every friday at 16:00" "summarise this week's commits" --folder ~/code/app

You see what it will do and its next three times, and agree first. When it's time, you're told in a notification. If the Mac was asleep, it happens on waking.

A job is a reminder, something a small model looks up, or, when no small model does it, a task for the large model. A job only looks. For the large model that's held to by more than its instructions:

- Its commands run in macOS's sandbox. They can write only to a folder that's thrown away, and can't open apps, stop programs or read anything of yours but the job's folder. What auto mode would ask about isn't run at all.
- It either reads the one folder you gave it, with no network, or looks online, with no files, commands or memories. So a page it reads can't have it send your files anywhere.
- Anything else that would ask you is refused, and the job's history says what it was.
- It's stopped after half an hour.
- It's given what it said last time, so it can say what's new.

`whittle jobs` lists them, with when each is next and how it last went. `whittle jobs show ID` has all it last said, since a notification has room for 220 characters. `whittle jobs history` lists every run kept: the latest 50 of each job, and for 30 days once a job is gone. `run ID` does one now, `pause`, `resume` and `cancel` take an ID too, and `change ID --when WHEN` or `--what WHAT` changes one, once you've agreed. The TUI has them all on its Jobs screen.

Other agents have `jobs`, which lists them, and `job_set`, which asks you before anything's set.

For apps: every command takes `--json`. `add` and `change` then give back what would be set, with `"agreed": false`, and set it only with `--yes`. `whittle jobs watch` prints a line of JSON for each run as it's done, and while it's running, the app shows the notifications and Whittle doesn't. It stops when its input closes, so it doesn't outlive the app. `"timed": true` is one whose time came, and the rest were done by hand, which need none.

## Looking back

Each time a text model or writer answers, Whittle notes on this Mac which size answered, whether its checks passed, and why not, with keys and the like hidden. `whittle retro` shows it, as "passed its checks N of M times", along with the requests no model was right for (see [Making models](#making-models)), and offers changes:

- A model can try a smaller size first (its `ladder`), and move up when the smaller one fails its checks. A size that's mostly wrong is mostly skipped, and `whittle retro` offers to stop trying it.
- A model whose checks nearly always pass might do with a size smaller. That's only offered once the smaller one has given the same answers as its own on 19 of 20 requests it got right, because checks only tell that an answer's in the right form. Tried first, tiny passed the triage, to-json and plain checks, yet got 16 of 20, 8 of 16 and 9 of 14 right, against 20, 14 and 14 for medium, and saved no time. So no model in the starter set has a ladder.
- `whittle retro NAME` has the large model suggest a sentence or a few examples, from half of what went wrong. It's only offered if it does better on the other half, which the large model never saw, and no worse on requests that were right.

Only words change, kept in `~/.whittle/tuned`, never a model's checks. Nothing is trained, and nothing changes unless you say yes. `whittle retro undo NAME` puts one back, and `whittle retro clear` forgets what was noted.

### In the terminal

`whittle tui`, or `whittle` on its own in a terminal, opens on a chat, the first of nine screens. Tab goes to the next, and 1 to 9 to any of them, once Esc has taken you from writing to your list of chats; `?` lists the keys there, and q or Ctrl+C quits and puts the terminal back as it was. Run from a script, a pipe or CI, `whittle` on its own prints the help, as `whittle help` does.

- Chat: a chat with Whittle in the folder you're in. `whittle chat` opens it too. See [Chat in the terminal](#chat-in-the-terminal).
- Models: every model added here and every one in the shared index, each with what it's for, its kind, the size it needs, its score and its reader's adapter (shared, taught here, or none). Enter shows what `whittle show` does, and what it can run. `a` adds a shared one, `d` removes one, each the way `whittle add` and `whittle remove` do, after you've read what it does and said yes. One with a lab shows all `whittle add` shows about what its lab runs, to scroll through with the arrows before saying yes, and a chain whose steps aren't added shows and asks about them with it.
- Stats: what `whittle stats` shows for the last 7 days, read again every 5 seconds, with the latest sessions. Enter opens one, as `whittle stats session` shows it: each request's steps against its time, agents side by side, and what stands out. Enter there folds and unfolds a request, or an agent's own calls. It only reads.
- Retro: the requests no model was right for, by the model that might take them, and the models whose answers failed their checks. `t` has a model take one, `n` starts a new model from it, and `f` forgets it, as `whittle retro teach`, `new` and `forget` do, each after a yes.
- Settings: every setting `whittle settings` shows, what it is now and what it does. Enter or space turns the orchestrator, `serve specialists` and stats on or off, at once; Enter on how long stats are kept, how long an idle model server stays loaded, the default large model or web search opens a small chooser, with typed digits for a number and a typed address for SearXNG. Each change is its command's, checked the same way, and what it says shows at the bottom. The engine, adding a large model and your folders, which download or need more than a key, show their command instead, and `T` teaches the orchestrator.
- Evals: a row for each large model `whittle eval` scored on this Mac at each effort, such as `glimmer · low` and `glimmer · xhigh`; runs from before the effort was kept are `glimmer · effort not kept`. Each suite comes from the newest finished run of that model and effort that has it, so a run with `--suite json` alone doesn't hide the rest, and a row made from more than one run says which. `now` marks the row at the effort the model answers at now. Each row has when, on which Mac, each suite's pass rate and how fast it writes. Under them, two rows are side by side, as `whittle eval compare` sets them, with the better number marked: the newest two, or two marked with space, which can be one model at two efforts. When the two thought at different efforts, it says so. Enter shows each case, attempt by attempt, and what went wrong, with the effort it ran at. It only reads `evals.db`: an eval loads the model and takes minutes, so it's run in a terminal, with `whittle eval NAME`.
- Memory: what agents on this Mac have saved in the shared memory: how much each effort has, the newest first, and the picked one in full with what it follows on from. Enter reads it, `f` shows one effort at a time, and `x` forgets it, after a yes. To search, `whittle memory search WORDS`.
- Jobs: what's scheduled, when each is next, how it last went and all it said. `n` sets a new one and `s` does one now, each after a yes; space pauses one or sets it going again; `x` cancels it, after a yes. See [Scheduled jobs](#scheduled-jobs).
- Projects: each with its brief, its folders, how many chats it has and what's remembered of it. `c` starts a chat in one, `n` makes one, `e` changes it, `x` removes it, after a yes, and `i` copies Whittle Assistant's. See [Projects](#projects).

**The mouse** works too. A click picks a row, and a click on the row that's picked is Enter. The screens along the top, the keys along the bottom, a dialog's `y` and `n`, and your chats take one click. When a chat asks something, one click picks an answer and another gives it. The wheel scrolls. While Whittle has the mouse, most terminals still select text if you hold Shift, Option or Fn; `/mouse` in a chat gives it back until you type it again.

Once something's done, what it leaves to do is offered there, a question at a time, and only done with `y`:

- A lab needs a program that isn't on this Mac, such as Elixir or Node: it names the command that installs it, `mise use -g elixir@latest` (with `erlang@latest` too if Erlang isn't here) or `mise use -g node@lts` when mise is installed, or else `brew install elixir` or `brew install node`, runs it, shows what it prints, and says whether the lab is ready. With neither, it gives the link, as before. `whittle add` asks the same in a terminal.
- What a lab uses isn't installed yet: `npm ci --ignore-scripts`, as `whittle setup NAME` does.
- A shared adapter couldn't be downloaded: try again, as `whittle update` does.
- The orchestrator is out of date: teach it. That trains a model on this Mac, for about 5 to 10 minutes (the orchestrator, up to 90), so the question says first whether the Mac is fit for it now, as `whittle check` does: plugged in, charged, enough memory free, no other large model running. If it isn't, it only says why, and nothing starts; and it's checked again when you say yes.

Long work, such as installing, downloading or teaching, shows a bar in the accent colour with how far it's got, where it says (bytes downloaded, teaching's epochs and steps, an installer's percentages), and the last line it printed. Esc hides it and it carries on, with its bar at the bottom, until it says it's done (`p` shows it again); nothing else that changes anything starts meanwhile, and q asks first, as quitting stops it. On a terminal, `whittle add`, `whittle update` and `whittle setup` draw the same bar for the shared adapters' downloads and npm.

It needs a terminal: run from a script or an editor, or with TERM unset or `dumb`, `whittle tui` says so and stops.

### Chat in the terminal

`whittle chat` opens a chat in the folder you're in, with nothing else to set up. It's what an editor gets over ACP, on a screen of its own: a small model answers if one does what you ask, and the large model takes the rest. The large model can read the folder, run commands and look online, and asks first as it does anywhere else (see auto mode in `whittle help auto`).

- **Writing.** Enter sends, and Ctrl+J starts a new line, as do Option+Enter and, in terminals that tell them apart, Shift+Enter. What you paste goes in as it is, and is never sent by a line break in it. Esc stops an answer.
- **While it answers.** Enter adds what you write to a queue, shown above the line you write on, and the queue goes as one message when the answer is done. A message that starts with `/` goes on its own. To send it all now, press Enter again on the empty line: that stops the answer first. Ctrl+Enter does it in one go, in terminals that tell it from Enter. The up arrow on an empty line takes the last one back to change it. Esc stops the answer and leaves the queue until you send it, as does an answer that went wrong. The queue is only in the terminal: quitting drops it.
- **Pictures.** A picture a step gives, such as a browser's screenshot, shows as a line with its size. Ctrl+P, or `/picture`, opens the latest in Preview, from `~/.whittle/shown`, where those over a day old are deleted the next time one is opened. A chat that's opened again no longer has them.
- **`/` commands.** Typing `/` lists what can come after it, and the arrows and Enter pick one. Whittle's own are done at once and sent to no model: `/new`, `/chats`, `/model`, `/effort`, `/project`, `/stop`, `/steps`, `/picture`, `/servers`, `/tokens`, `/settings`, `/help` and `/quit` among them. `/model NAME`, `/effort LEVEL` and `/project NAME` pick one without the list. Then come your skills: `/NAME` and what you want has the large model use that one. More letters narrow the list, Tab writes a name out, and Esc puts the list away.
- **When it asks.** The question takes the place of what you're writing, with all it would do: a command, or a file's changes line by line. PgUp and PgDn read through it. Pick an answer with the arrows, then Enter; Esc is no. Letters do nothing there, so what you were typing never agrees to anything.
- **Markdown.** Answers are drawn with their headings, lists, tables, quotes and code. A link shows where it goes. What Markdown would leave out shows as it was written. A question about a command shows the command exactly as it is.
- **What it did.** Each step has a line. Ctrl+G shows what each one gave and printed. The arrows, PgUp and PgDn scroll, and what you're reading holds still while more is written.
- **Your chats.** Esc goes to the list: this folder's chats, the latest first, and `f` for every folder's. They're the sessions Whittle keeps for editors and Whittle Assistant too, so you can carry on one from there. Enter opens one, in its own folder, and `n` starts a new one. A chat you leave while it's answering carries on, and the list says when it needs you.
- **Projects.** `/project` starts a new chat in one of your [projects](#projects). In a folder that's in a project, a new chat is in it already. The list then has that project's chats.
- **Which large model.** In the list, `m` picks the one for this chat, and `e` how much it thinks first.

Quitting stops an answer that's still going, so it asks first. A chat is kept as each answer is finished.

A lab's program is found on PATH, or else where mise (`mise which`, then `~/.local/share/mise/installs`, or `$MISE_DATA_DIR`), asdf or Homebrew installed it, so one that's installed is found even where your shell hasn't put it on PATH. Shims aren't taken: the sandbox goes by where the program really is.

### Projects

A project is something you're working on: a name, a brief, up to 10 folders, and what's remembered of it. Make one on the TUI's Projects screen, or with:

    whittle projects add "Garden" --folder ~/code/garden --brief "A planner for the allotment. Elixir, no JavaScript."
    whittle projects change garden --brief - < brief.md
    whittle projects show garden

The large model is told the brief (up to 8,000 characters) and the newest of what's remembered when a chat in the project opens, works in the first folder and can use the others. What it saves to the shared memory is tagged with the project. Small models are only given what you ask. A brief you change reaches chats opened after that.

Projects are kept in `~/.whittle/projects.json`. Whittle Assistant keeps its own: `whittle projects import` copies them over, and after that a change to one isn't made in the other. Removing a project leaves its chats, its folders and its memories. A model that runs `whittle projects` to add, change or remove one has to ask you, in auto mode too.

Over ACP, `session/new` takes a project's id in `_meta.whittle.project`, and `session/list` gives it back.

### Stats

Whittle also keeps what it does in `~/.whittle/whittle.db`, apart from memory and only for you: each request, however it came (`whittle run`, ACP, MCP, `/v1` or `/ask`), with who asked, the request with keys and tokens hidden, the model and size, what decided it, how it came out (answered, composed, handed on, missed or failed), whether a program checked it, how long it took, the chat it's part of, and each step: when it started, how long it took, the agent or tool it was in, the effort, and how many tokens it read and wrote, when the model's server says. A tool is kept by name, never with what it was given or gave back. A request sent straight to a large model is kept too, in its chat, and isn't counted with those Whittle decided; one `/v1` passes on has its text only when a person wrote it, not when it's a tool's result. The model servers started, used again and stopped; and each teaching (`whittle train`, `whittle orchestrator teach`, `whittle retro NAME`), with its steps, minutes, peak memory, scores and whether it was kept. It's noted where requests are decided and answered, and written a moment later by one process, so it never slows an answer; what can't be written is dropped, never said. Several Whittles write to it at once, each waiting its turn. What `asked.jsonl` and `missed.jsonl` held before is imported once; the files stay.

`whittle stats` shows the last 7 days (`--days N`, one `MODEL`, or `--json`): how many each model took, how they came out, median and 90th percentile times, small against large, the busiest hours, what was missed or failed by the model that might take it, the model servers loaded, teaching, and the latest requests with their steps.

`whittle stats sessions` lists the latest chats, and `whittle stats session N` shows where one's time went: each model call, tool and agent drawn against time, with a wait for a model's first words apart from its answer, and waiting for you apart from what a tool took. Under each request is what stands out, only from its own numbers: a long time before the large model was asked, a model that had to load, small models that couldn't answer, an agent the rest waited for, a tool called over and over, or tokens read a second time. What one terminal asks is a session until half an hour passes. A `/v1` client is only in a session if it says which, in an `x-session-id`, `x-session-affinity` or `session_id` header or as `prompt_cache_key`. An answer you stop isn't kept. `whittle good` and `whittle bad` say how the last answer from this terminal went, or one by its number, with a note; an editor sends the same over ACP as `_whittle/feedback`, `{"request": ID, "good": true, "note": "..."}`. It's kept 90 days (`whittle stats keep DAYS`), `whittle stats forget` wipes it, `whittle stats off` keeps nothing more, and `whittle check` says which, how big it is and how many requests it has.

## Making models

- `whittle make "answer questions about our releases"` has the large model build one. Any other model or agent can too: `whittle make --brief` prints what to ask it, and `whittle make --draft FILE` checks and scores what it wrote. Either way it's only added if you say so, and nothing is trained.
- `whittle retro` also lists, numbered, the requests no model was right for, which Whittle keeps on this Mac. `whittle retro teach NAME 1 2` gives them to a model you have, `whittle retro new NAME 1 2` starts building one for them, and `whittle retro forget 1 2` drops them.
- `whittle practice` has the default large model write examples for a small one. Add one with `whittle large add`: see [Engines](#engines). `whittle review` checks them, `whittle test NAME` scores a model, and `whittle test router` scores the sorting.
  - Each batch has its own theme, shape of data (a list, an API's nested reply, an object keyed by id, lists side by side, a tree, JSON lines or CSV), skills and way of asking. Both are kept with each example, as `shape` and `skill`. An example is only kept if the large model, asked again, writes a command that gives the same result.
  - The shell helper is tested on two sets, scored apart: 100 in `priv/shell/tests.txt`, and 124 wider ones in `priv/shell/fresh.txt`, by skill. They were written by hand from common jobs, not taken from real requests. No practice example can be one of them, or nearly one.
- `whittle show NAME` shows what a model is for, a few examples, how its answers are checked and put right, and its score. Harnesses can be linked, so several models share one. Whoever changes one is told which others are linked, and those are scored again before it's called ready.
- `whittle guide` ends with the ways components can look ("a login form in the linear style"), and `whittle guide look NAME` prints one's rules, for you or any agent to design by. Add your own in `~/.whittle/looks/NAME`, with a `look.css` and a `rules.md`.
- Models can take advice from skills: `whittle skill add NAME` copies one of yours. Skills haven't reliably helped so far, so score yours with and without.

Read `whittle guide` first, or point your agent at it: it's a skill, in `priv/skills/whittle-model`. `whittle verify FILE` checks a model without adding it.

## Sharing

A model is a JSON file: words and checks. `whittle share NAME` saves one, without your own requests, and `whittle add FILE` adds one. So does `whittle add someone/their-models`, for a GitHub repository with models in `models/NAME/model.json`. The shared ones, in [whittle-models](https://github.com/filipecabaco/whittle-models), are laid out that way, and added the same way.

A model that writes code is a folder, with what tries that code:

    models/NAME/
      model.json   what it's for, its instructions, its harness, and what its lab needs: "needs": ["node"]
      lab/         the program that tries its answers, named in model.json: "lab": "run.mjs"
      skills/      its own skills, each a folder with a SKILL.md
      tests.json   its tests, each a request and what tries the answer (optional)

`elixir`, `rust`, `swift`, `apple`, `sql`, `typescript` and `react` in whittle-models are these. Its harness checks with `"lab"`. The lab gets a line of JSON, `{"code", "test", "request", "before", "token"}`, and answers with the token and `{"ok": true}`, or `{"ok": false, "why": "..."}`; `whittle guide` has the rest. One that compiles Swift needs Xcode, or its command line tools for what isn't for an iPhone. A lab is someone else's code, so:

- It runs in a sandbox, new each time: no network, nothing to read in your home folder but its own lab and what runs it, nothing to write but a folder of its own that's removed after, 40 seconds and 2 MB of output.
- `whittle add` shows what it runs, with what, and what it installs, and asks. It's only added from a terminal, never from a script, an agent or an app.
- What it uses is only installed from its `package-lock.json`, from npm, with `npm ci --ignore-scripts`, into Whittle's copy, once you've said yes. `whittle setup NAME` does it again, once node is here. `whittle check` says what each lab still needs.
- `whittle verify FOLDER/` refuses links, anything that isn't text, files marked to run, a way in other than the one model.json names, install scripts, and dependencies from anywhere but npm. Skills are only Markdown.
- Every file is agreed to: if any changes, its lab isn't run until it's added again. `whittle share NAME` saves the folder, and `whittle publish NAME` puts all of it in your repository.

A chain is a model that's other models, in turn, each about what the one before gave, as `--file` gives it. It names models and what to ask each, and nothing else, so it can't run anything they couldn't alone, and a step that changes something still asks first:

    {"name": "repo-stats", "kind": "chain", "about": "Stars and forks of a public GitHub repository",
     "steps": [{"model": "curl", "request": "get https://api.github.com/repos/{repo}"},
               {"model": "jq", "request": "stargazers_count and forks_count"}]}

A step's request can use `{request}`, what was asked, `{repo}`, an owner/name said in it, and `{data}`, a line of what the step before gave. A chain has 2 to 6 steps, never names a chain, and passes at most 200 KB from one to the next. It's found by its `route`, like any model, or named with `--model`: Whittle never splits a request into steps itself. Adding one shows its steps, and offers to add the models it uses that aren't. `repo-stats` in whittle-models is one.

`whittle search` lists models people have shared, and `whittle add NAME` adds one. They're in [whittle-models](https://github.com/filipecabaco/whittle-models), whose CI publishes the list, https://filipecabaco.github.io/whittle-models/index.json, which the website shows too. `WHITTLE_INDEX` can point Whittle at another. The list pins each model to a commit and the SHA-256 of its model.json and of every file in its folder, so what's added is what was listed, whatever changes there later. Being listed isn't being trusted: it's checked like any other, and every command it has is shown before it's added.

To share one with everyone, open a pull request on whittle-models that adds its folder, `models/NAME/`. Its CI runs `whittle models check`, the same checks `whittle add` makes and a few more, and once it's merged, `whittle models pin` lists it, pinned to that commit. `whittle publish NAME` does it another way: it saves the file for you to read first, then, with `gh` and asking before each step, puts it in your own public `whittle-models` repository and opens a pull request to list it from there, in whittle-models' `listed.json`.

A model and the list each have a format, `"format"` in model.json and at the top of the list. The list's is 1. A model's is 1 too, and left out, unless it's only for an iPhone, which is 2. A Whittle refuses a model or a list in a newer format than it reads, and says to update. Whittle 0.1.4x and before read the list from this repository's `docs/index.json`; it's kept as it was when the models moved, so they still add the models they knew.

**Shared eval suites.** whittle-models can have eval suites too, in `evals/NAME.json`. `whittle models check` checks each with the checks `whittle eval add` runs, and `whittle models pin` lists them in the Mac's index under `"evals"`, each pinned to the commit that last changed it and the SHA-256 of its file, with its name, what it's about and how many cases it has. The list's format doesn't change: a Whittle from before reads it as it did. `whittle eval search` lists them, and `whittle eval add NAME` downloads one, checks its SHA-256 and the checks again, shows it, and asks.

**Shared adapters.** A tiny model's reader, which `timezone`, `schedule` and `curl` have, is taught to read requests into a little JSON, and learns nothing about the Mac it's taught on, so it's taught once, with `whittle train`, and shared with its model. `whittle add`, `whittle setup` (for the starter set) and `whittle update` download it from a release of whittle-models, as the index pins it, under the model's `"adapter"`: the exact base it's for, what it `fits` (the reader's key, from its base, instructions and examples, so a model whose `reads` changed takes none), the URL, SHA-256 and size of each file, the scores of the gate it passed, and when it was trained. Only `adapters.safetensors` and `adapter_config.json` are taken, at most 64 MB, each checked against its size and SHA-256 before it's kept, its config a LoRA one for that base and its weights laid out as safetensors are; nothing in it is ever run. It's kept in `~/.whittle/adapters/.shared/NAME/KEY/`, marked shared, apart from one taught here, and the reader is on from the first request. One taught here is used instead only if it's on and got at least as many right for as many tests, with no more let through; `whittle list`, `whittle show NAME` and `whittle check` say which is used, shared or trained here, and how it scored. Offline, or if a download fails, the model works by its rules, Whittle says so, and `whittle update` tries again. The orchestrator's adapter is shared the same way, at the top of the index, as `"orchestrator"`, for the starter set's specialists: it's downloaded, into `~/.whittle/orchestrator/shared/`, once the medium model is, and loaded only while the specialists here are exactly those (its `fits` is their fingerprint, with the shared readers on). Add or remove a specialist and it isn't loaded; `whittle check` says so, and offers `whittle orchestrator teach`. To share an adapter taught here: `whittle models adapter NAME --out DIR` (or `orchestrator`) packs one that passed its gate, writes its pin, and prints the `gh release create` command and where the pin goes, `adapters/NAME.json` in whittle-models, whose CI checks it and downloads each file to check it too.

## Keys

Linear is connected by signing in, in your browser, the first time it's needed. Whittle can only read, and no key is made. `curl` can use a key you've saved for any other site. Both are kept in the Keychain and only sent to that site.

    whittle connect linear
    whittle connect api.example.com
    whittle disconnect linear

Signing in is OAuth with PKCE, so there's no app secret to steal. GitHub and Supabase are read with `gh` and `supabase`, which have their own.

### Tokens for commands

Some work needs a token of yours, such as a deploy with `fly` or a call to an API. Save it once, under the name its program looks for:

    whittle secret add GITHUB_TOKEN --program gh --site api.github.com
    whittle secret                                                 # what's saved, and what each is for
    whittle secret allow GITHUB_TOKEN --site uploads.github.com    # add to what it's for
    whittle secret add TRACKER_TOKEN --server tracker              # for one of your MCP servers
    whittle secret remove GITHUB_TOKEN

`add` opens a page in your browser to paste it in. It's kept in the Keychain, along with what it's for. Don't paste one in a chat: a chat is saved, and the model reads it.

The large model is told the names and what each is for, never the tokens. It uses one in two ways:

- `run_command` with `secrets`: the program finds the token in its environment, under its name.
- `web_request`: Whittle makes the request itself, over https, with the token in the `Authorization` header (`--header X-Api-Key` when you save it, for a site that wants another). It doesn't follow redirects.

Whittle runs both itself, so the app isn't given the token either. In what comes back, the token is hidden, as `[GITHUB_TOKEN, hidden by Whittle]`: as it is, in base64, in hex and in a web address, and any 12 characters or more in a row of those. The large model's other tools hide it too, such as in a file it reads.

In [auto mode](#auto-mode), a token goes ahead for what it's for: one of its programs, run on its own, or one of its sites. A pipe, a variable or a second command asks first, as something else could read the token. So does deleting, and changing something online with `PUT`, `PATCH` or `DELETE`. A `POST` to one of its sites goes ahead, unless it says it deletes or cancels something. A [scheduled job](#scheduled-jobs) can't use one.

A program you give a token to can do anything with it, so Whittle turns down the ones that run or send whatever they're told, such as `sh`, `python3` or `curl`. If a program writes a token some other way, such as backwards, it isn't found to be hidden. Give a token the least access it needs, where you make it.

To use one yourself, from a script or from another agent: `whittle secret run GITHUB_TOKEN -- gh repo list`. Agents that use `whittle mcp` are told the names and this command, and the `whittle-secrets` skill in `priv/skills/` says it in full.

A saved token is also hidden in all that Whittle keeps: the memory agents share, stats, refs and eval results. Saving one hides it in the memories that have it already.

For apps: over ACP, a call that uses a token says which in `"_meta": {"whittle": {"secrets": ["GITHUB_TOKEN"]}}`, so having allowed a command isn't taken for allowing it a token. `whittle secret --json` lists them, `whittle secret add NAME --stdin` reads the token from its input, and `whittle secret allow NAME --yes` is for once the person has agreed. `--only` makes what's given all it's for.

### Connectors

What Whittle knows about each site is a connector, a small JSON file: its name, the word to type, and the ways in it offers. A new site needs no new code. Linear, GitHub and Supabase come with Whittle, in `priv/connectors`, and can't be changed. Each model that uses an account names its connector, by the site's host: `"connector": "api.linear.app"`. That's all it says about getting in; every `curl` command it has must go to that host, which `whittle verify` checks. Whittle chooses the way in, not the model: a signed-in program where the connector names one (`gh` for GitHub, `supabase` for Supabase), signing in where it has `oauth`, otherwise a key. The connector also says how what gets in is sent, in `header` (`Authorization: ` unless it says otherwise). Older models with a `"key"` header still work, and `whittle verify` suggests naming the connector instead.

    whittle connector draft api.example.com
    whittle connector add ~/.whittle/connectors/drafts/api.example.com.json
    whittle connector list
    whittle connector remove api.example.com

`draft` reads what the site publishes about signing in (RFC 9728's protected resource, then RFC 8414's authorization server), over https, with no redirects followed and nothing of yours sent. The large model fills in what isn't published: the site's name, the fewest scopes that only read, and where to make a key. Everything is checked, and what fails is left out with a note saying why:

- every address is https and on the site's own domain;
- PKCE uses S256;
- every scope reads and nothing more;
- the key is only tried against the site itself;
- nothing secret can be in the file at all.

Nothing is added until you've read it and said yes, in a terminal.

A site that lets apps register themselves (RFC 7591) is signed in to with an app Whittle registers on your Mac the first time you connect, without a secret. A site that only signs in apps that keep a secret, as Supabase's API does, is connected with a key. So is a site that publishes nothing, such as GitHub's or Notion's API, unless someone registers Whittle as its app.

## The website

It's built from `site/` into `docs/` with `mix run --no-start site/build.exs`, and CI puts it on GitHub Pages on every push to main. Its look, and Whittle's, is written down in `DESIGN.md`.
