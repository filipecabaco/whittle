<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="site/assets/brand/wordmark-on-dark.svg">
    <img src="site/assets/brand/wordmark.svg" alt="Whittle" height="44">
  </picture>
</p>

Whittle makes and runs micro models: small, offline models that are each good at one job. It answers what doesn't need a large model with a program, a 0.8B model or a 4B model on your Mac, and leaves the rest to the large model you run. Models run with the network off.

    $ whittle run "what time is 3pm in tokyo in lisbon"
    Tokyo: 15:00, Sat 12 Dec
    Lisbon: 06:00, Sat 12 Dec

It needs macOS on Apple silicon.

## Quick start

For macOS on Apple silicon:

    curl -fsSL https://filipecabaco.github.io/whittle/install.sh | sh

The [script](docs/install.sh) downloads the latest release, checks its SHA-256, and puts `whittle` in `~/.local/bin`. It uses no `sudo` and edits no shell files: if that folder isn't on your PATH, it prints the line to add. `WHITTLE_VERSION=v0.1.0` picks a release, and `WHITTLE_PREFIX=DIR` installs to `DIR/bin`.

It then runs `whittle setup`, which lists what's missing and how big each part is (uv 20 MB, MLX 400 MB, the tiny model 1.7 GB, the medium one 3 GB) and asks before each download. `whittle setup --yes` agrees to all of it, for scripts. `whittle check` says what's ready and what to run next. A few things work with nothing set up:

    whittle run "what time is it in tokyo"
    echo '{"users": [{"name": "Ada"}, {"name": "Lin"}]}' | whittle jq "how many users"

To build it yourself instead: `mise exec -- ampoule release` in a clone, which leaves the binary in `_build/prod/ampoule/`.

Then:

    whittle route "name and age as json from: Ana is 30"    # which model would take it, and why
    whittle run "what time is 3pm in tokyo in lisbon"       # an answer (--model NAME to choose the model)
    whittle do "which docker containers are running"        # run a command: Docker, Kubernetes, Bluetooth, this Mac
    whittle models                                          # every model, by what it's for

## How it picks

Each model says what it needs to run: no model at all (a program such as `date` works it out), a `tiny` model (0.8B), a `medium` one (4B), or the `large` one you run. Whittle uses the one that needs least. `whittle route` says which, and why:

- What's plain from the words is settled by rules, however long the request.
- A short request that isn't plain is put to the medium model, which takes about half a second. It has to say the same twice.
- Anything else is left to the large model, as a wrong answer costs more than a slow one.

It isn't a language model: it compares the request with ones each model is known to handle. Of 40 requests nobody had tuned it on, 20 were for a small model: it sent 15 to the right one and 1 to the wrong one. Of the 20 that needed the large model, it left 18 alone.

## Models

Built in, from `whittle models`. Scores are from tests: for the code models, tasks someone else wrote; for the medium ones, tests written alongside them, so they're kinder.

| For | No model | Tiny | Medium | Large |
| --- | --- | --- | --- | --- |
| Looking things up on this Mac | `schedule`, `timezone` | `bluetooth`, `docker`, `k8s`, `mac` | | |
| Looking things up online | `curl` | | | |
| Saying or sorting a few words | | `emoji`, `namer`, `screen-maker`, `widget-maker` | `plain` (14 of 14), `triage` (20 of 20) | |
| Picking apart or tidying data | | `jq`, `leak-guard` | `to-json` (14 of 16) | |
| Writing code | | `shell-helper` | | `elixir` (12 of 24), `react` (31 of 38), `rust` (20 of 24), `sql` (21 of 24), `typescript` (20 of 24) |

The code models try what they write in a lab: a sandbox with no network and none of your files, once you've run `whittle setup react` (or `elixir`, `rust`, `sql`, `typescript`). Queries are tried in a Postgres made for the purpose, never your own: `whittle tables FILE` tells it what tables you have. What couldn't be checked, it says so.

Also: `whittle widget "battery and disk"` fills one of four Raycast widgets, from what's listed in `lib/whittle/readings.ex`. `whittle jq "how many" file.json` picks things out of JSON. `whittle clean < FILE` hides private things in text before you share it. Built-in models are in `priv/models`, and everything Whittle writes is in `~/.whittle`.

## From other tools

**MCP.** `whittle mcp` speaks the [Model Context Protocol](https://modelcontextprotocol.io), so Claude Code or any other agent can hand work to the models on this Mac and spend fewer tokens. `whittle attach mcp` prints how to add it; for Claude Code that's `claude mcp add --scope user whittle -- whittle mcp`. Its tools:

- `small_model` has a small model answer: the time somewhere, this Mac's battery, what Docker's running, text into JSON. Whoever asks is another model, so it only looks: it changes nothing, goes nowhere online, and uses none of your accounts.
- `local_agent` takes a whole task in a folder, as `whittle acp` does: a small model if one does it, or else Pi with the local large model. Pi only runs if `WHITTLE_PI` names a sandboxed one, such as `pi-local`; plain `pi` is only for `whittle acp`, where you watch it work. It asks you first, through the agent's app, before it starts the large model or changes anything. An app that can't ask you (one without MCP elicitation) gets a no. See [What asks first](#what-asks-first) for the folders it won't work in.
- `pick_model` says which model would take a request and what it needs, and `list_models` lists them.

**ACP.** `whittle acp` speaks the [Agent Client Protocol](https://agentclientprotocol.com) over stdin and stdout, so an editor or app that does too can use Whittle as an agent. In Zed's settings, for example:

    "agent_servers": {"Whittle": {"type": "custom", "command": "/full/path/to/whittle", "args": ["acp"]}}

Each prompt goes to the smallest model that would do. Look-ups answer straight away, and a change is sent as a permission request that only runs if it's allowed, so check that the app asks you. `/docker`, `/linear` and so on ask one model. With [Pi](https://pi.dev) installed, what no small model does goes to Pi, in the session's folder, and `/large` sends anything there. Sessions get the app's MCP servers, over stdio or HTTP, and its extra folders, and can be listed and reopened. Pi's questions come to you as permission requests. Set `WHITTLE_PI` to start Pi some other way, such as through a wrapper that sandboxes it. If that sandbox only lets Pi reach some ports on this Mac, an MCP server over HTTP needs one of them.

**yaah** speaks ACP: add `whittle acp` as an agent. Its MCP servers go along to Pi, as above.

**Pi.** `whittle attach pi` adds Whittle to Pi. `/small REQUEST` has a small model do it, and Pi's own model isn't told. `/large REQUEST` hands it to the large model. A tool lets Pi's model ask a small one; what the tool finds goes to whichever model Pi is using, which may be online.

`whittle serve --pi --large PROGRAM --at URL` puts Whittle beside a sandboxed Pi. Pi tells it what was typed, and Whittle decides: a small model answers what it can, and the rest goes to a larger model, which Whittle starts once you agree. `PROGRAM` is whatever runs it, and `URL` is where it answers. It stops when the last Pi closes, or after 15 idle minutes. Pi only does as it's told, as its agent could say anything on its behalf, so Whittle has Pi ask you before it changes anything, fetches an address, or looks at GitHub, Linear or Supabase. Git is only chosen by Whittle and run in the sandbox, because a repository's own settings can have Git run programs. `whittle allowed` lists what you've said yes to for good, and `whittle allowed clear` forgets it.

`whittle serve` listens at 127.0.0.1:4748, which anyone on this Mac can reach, so it answers only requests that carry the key in `~/.whittle/serve-key` in an `x-whittle-key` header. Whittle reads it, and Raycast asks through Whittle. A sandboxed Pi can't, so whoever starts it tells Whittle, with the key in `pi-key`, which token it gave Pi, and that token is Pi's key.

**Raycast.** `whittle attach raycast` adds an extension: Ask Whittle, Run a Command, Missed Requests, Make a Widget and Clean Clipboard, a widget of recent answers, and the four widgets `whittle widget` fills. It answers faster while `whittle serve` is running.

## Engines

Small models run on MLX, through Whittle's own Python, unless you say otherwise. `whittle engine` says what runs each size, and moves one:

    whittle engine tiny llama.cpp unsloth/Qwen3.5-0.8B-GGUF:Q8_0
    whittle engine medium splash unsloth/Qwen3.5-4B-GGUF:Q4_K_M
    whittle engine tiny openai --at http://localhost:11434/v1 --model qwen3.5:0.8b
    whittle engine tiny mlx

Whittle starts llama.cpp and splash itself when they're wanted, offline, in a sandbox that lets them listen on this Mac and reach nothing, and stops them after 15 idle minutes. They load models you already have. Anyone on this Mac can listen on its own addresses, so each server Whittle starts gets a key from `~/.whittle/engine-key`, which only you can read. It's passed in the server's environment, never its command line, where `ps` would show it. If something at that port answers without the key, someone else got there first: Whittle sends it nothing and says so. `openai` is any server you run behind an OpenAI-style address on this Mac, such as Ollama, LM Studio or vLLM; if it wants a key, `--key-from FILE` says where it is. A trained model, and a model made from something else, always runs on MLX, the only one that trains (training is switched off for now). A server that won't say how likely each answer is, as splash won't, still sorts, but sure of nothing.

## What asks first

A person agrees to changes, going online and connecting. Another model can't agree for them.

- Looking runs straight away, so it must change nothing. Anything else asks first, each time, unless Whittle knows it's harmless. Adding a model shows every command it has. Models can only use `git`, `gh`, `docker`, `kubectl`, `orb`, `supabase` and `curl` (to get an https address), with `jq` to pick out what matters.
- `small_model`, over MCP, only looks.
- `local_agent` asks before it starts the large model, and before using a model that can go online, use your accounts or run programs in the folder: `curl`, and any model you've added that runs commands, such as `git`, `github`, `linear` or `supabase`. `mac`, `bluetooth`, `docker`, `k8s`, `timezone` and `schedule` only need this Mac.
- `local_agent` won't work in `/`, your home folder or any folder above it, hidden folders in your home (such as `~/.ssh`), or `~/Library`. Links are followed first, so the folder it shows you is where it works.
- Whittle only looks for Git repositories in the folders you name: `whittle folders ~/code`.
- A repository's own settings can have Git run programs. Every Git command Whittle runs, or has Pi run, switches those off: `-c core.fsmonitor=false -c core.pager=cat -c diff.external= -c core.hooksPath=/dev/null`, with `GIT_CONFIG_NOSYSTEM=1` where Whittle runs it. With `diff.external` empty, a plain `git diff` fails rather than run something, so a model's diff needs `--no-ext-diff`.

## Looking back

Each time a text model or writer answers, Whittle notes on this Mac which size answered, whether its checks passed, and why not, with keys and the like hidden. `whittle retro` shows it, as "passed its checks N of M times", and offers changes:

- A model can try a smaller size first (its `ladder`), and move up when the smaller one fails its checks. A size that's mostly wrong is mostly skipped, and `whittle retro` offers to stop trying it.
- A model whose checks nearly always pass might do with a size smaller. That's only offered once the smaller one has given the same answers as its own on 19 of 20 requests it got right, because checks only tell that an answer's in the right form. Tried first, tiny passed the triage, to-json and plain checks, yet got 16 of 20, 8 of 16 and 9 of 14 right, against 20, 14 and 14 for medium, and saved no time. So no built-in model has a ladder.
- `whittle retro NAME` has the larger model suggest a sentence or a few examples, from half of what went wrong. It's only offered if it does better on the other half, which the larger model never saw, and no worse on requests that were right.

Only words change, kept in `~/.whittle/tuned`, never a model's checks. Nothing is trained, and nothing changes unless you say yes. `whittle retro undo NAME` puts one back, and `whittle retro clear` forgets what was noted.

## Making models

- `whittle make "answer questions about our releases"` has the larger model on your Mac build one. Any other model or agent can too: `whittle make --brief` prints what to ask it, and `whittle make --draft FILE` checks and scores what it wrote. Either way it's only added if you say so, and nothing is trained.
- `whittle missed` shows requests no model was right for, which Whittle keeps on this Mac. `whittle teach NAME 1 2` gives them to a model you have, and `whittle new NAME 1 2` starts building one for them.
- `whittle practice` has a larger model write examples for a small one. Any that runs on this Mac behind an OpenAI-style address will do: start it, and say where it is with `whittle teacher http://localhost:8080/v1`.
- `whittle harness NAME` shows how a model's answers are checked and put right. Harnesses can be linked, so several models share one. Whoever changes one is told which others are linked, and those are scored again before it's called ready.
- `whittle looks` lists the ways components can look ("a login form in the linear style"), and `whittle look NAME` prints the rules, for you or any agent to design by. Add your own in `~/.whittle/looks/NAME`, with a `look.css` and a `rules.md`.
- Models can take advice from skills. Whittle comes with `elixir-recipes` and `rust-recipes`, and `whittle skill add NAME` copies one of yours. They haven't reliably helped so far (the large model got 21 of 24 Rust tasks with `rust-recipes` and 20 without, and 13 and 12 in Elixir), so score yours with and without.

Read `whittle guide` first, or point your agent at it: it's a skill, in `priv/skills/whittle-model`. `whittle verify FILE` checks a model without adding it.

## Sharing

A model is one JSON file: words and checks, never code. `whittle share NAME` saves one, without your own requests, and `whittle add FILE` adds one. So does `whittle add someone/their-models`, for a GitHub repository with models in `models/NAME/model.json`. The ones in `models/` here are added the same way.

`whittle search` lists models people have shared, and `whittle add NAME` adds one. They're listed in `docs/index.json`, which the website shows too. Each stays in its author's GitHub repository, and the list pins it to a commit and the file's SHA-256, so what's added is what was listed, whatever changes there later. Being listed isn't being trusted: it's checked like any other, and every command it has is shown before it's added.

`whittle publish NAME` shares one of yours. It saves the file for you to read first, then, with `gh` and asking before each step, puts it in your public `whittle-models` repository and opens a pull request to list it.

## Keys

Linear is connected by signing in, in your browser, the first time it's needed. Whittle can only read, and no key is made. `curl` can use a key you've saved for any other site. Both are kept in the Keychain and only sent to that site.

    whittle connect linear
    whittle connect api.example.com
    whittle disconnect linear

Signing in is OAuth with PKCE, so there's no app secret to steal. GitHub and Supabase are read with `gh` and `supabase`, which have their own.

## The website

It's built from `site/` into `docs/` with `mix run --no-start site/build.exs`, and CI puts it on GitHub Pages on every push to main. Its look, and Whittle's, is written down in `DESIGN.md`.
