# Whittle

Makes and runs micro models: small, offline, and good at one job.

    ampoule release            # packs it into one file
    whittle help               # what it can do

`whittle run` answers a request. A small router decides which micro model should take it, and says so if none should. It isn't a language model: it compares the request with ones each model is known to handle (`requests.txt` and its practice examples). `whittle route` shows what it picks.
`whittle models` lists every model by what it's for and what it takes to run: no model at all (a program such as `date` works it out), a `tiny` or `medium` model, or a `large` one. Whittle picks the one that needs least. What's plain from the words is settled by rules, however long the request. A short request that isn't plain is put to the medium model, which takes about half a second. Anything else is left to the large model, as a wrong answer costs more than a slow one. Of 40 requests nobody had tuned it on, it sent 15 of 20 to the right small model, 1 to the wrong one, and left 18 of 20 alone that it should have.

Whittle comes with `react`, `elixir`, `rust`, `typescript` and `sql`, which write code and need the large model. Each answer is tried in its lab. `to-json`, `plain` and `triage` are medium. The code models' scores in `whittle models` are from tasks someone else wrote. The medium ones' are from tests written alongside them, so they're kinder.

`whittle attach pi` adds them"""},
 {"## Using it from other tools\n", ~S"""
## Using it from other tools

`whittle mcp` speaks the [Model Context Protocol](https://modelcontextprotocol.io), so Claude Code or any other agent can hand small jobs to the small models and spend less: the time somewhere, this Mac's battery, what Docker's running, text into JSON. `whittle attach mcp` prints how to add it. It has three tools: `small_model` answers, `pick_model` only says which would and what it needs, and `list_models` lists them. Whoever asks is another model, so it only looks: it changes nothing, goes nowhere online, and uses none of your accounts.

 to Pi: `/small REQUEST` for you, and a tool for its model. What the tool finds goes to whichever model Pi is using, which may be online. `/small` doesn't.

`whittle practice` has a larger model write examples for a small one. Any that runs on this Mac behind an OpenAI-style address will do: start it, and say where it is with `whittle teacher http://localhost:8080/v1`.

`whittle attach raycast` adds an extension to Raycast: a command to ask, and a widget of recent answers. It answers faster while `whittle serve` is running.

`whittle missed` shows requests no model was right for, which Whittle keeps on this Mac. `whittle teach` gives them to a model you have, and `whittle new` starts building one for them.

`whittle widget "battery and disk"` fills one of four Raycast widgets. They only show things listed in `lib/whittle/readings.ex`. `whittle do "keep my Mac awake for an hour"` runs a command for you. A model picks it from the list in its `model.json`, and changes are shown first. `whittle clean` hides private things in text before you share it. Models run with no network.

Built-in models are in `priv/models`. Everything written while building one is in `~/.whittle`.

## Looking back

Each time a text model or writer answers, Whittle notes on this Mac which size answered, whether its checks passed, and why not, with keys and the like hidden. `whittle retro` shows it, and offers changes:

- A model can try a smaller size first (its `ladder`), and move up when the smaller one fails its checks. A size that's mostly wrong is mostly skipped, and `whittle retro` offers to stop trying it.
- A model whose checks nearly always pass might do with a size smaller. That's only offered once the smaller one has given the same answers as its own on 19 of 20 requests it got right, because checks only tell an answer's in the right form. Tiny passes the triage, to-json and plain checks, yet tried first it got 16 of 20, 8 of 16 and 9 of 14 right, against 20, 14 and 14 for medium, and saved no time. So none of the models Whittle comes with has a ladder.
- `whittle retro NAME` has the larger model suggest a sentence or a few examples, from half of what went wrong. It's only offered if it does better on the other half, which the larger model never saw, and no worse on requests that were right.

Only words change, kept in `~/.whittle/tuned`: never a model's checks. Nothing is trained, and nothing changes unless you say yes. `whittle retro undo NAME` puts one back, and `whittle retro clear` forgets what was noted.

## Beside a larger model

`whittle serve --pi --large PROGRAM --at URL` puts Whittle in charge of a sandboxed Pi. Pi tells it what was typed, and Whittle decides: a small model answers what it can, and the rest goes to a larger model, which Whittle starts once you agree. `PROGRAM` is whatever runs that one, and `URL` is where it answers. It stops when the last Pi closes, however that happens, or after 15 idle minutes.

Pi only does as it's told, as its agent could say anything on its behalf. So Whittle has Pi ask you before it changes anything, fetches an address, or looks at GitHub, Linear or Supabase. Git is only chosen by Whittle and run in the sandbox, because a repository's own settings can have Git run programs.

## Using it from other tools

`whittle acp` speaks the [Agent Client Protocol](https://agentclientprotocol.com) over stdin and stdout, so any editor or app that does too can use Whittle as an agent. Give it the command `whittle acp`. In Zed's settings, for example:

    "agent_servers": {"Whittle": {"type": "custom", "command": "/full/path/to/whittle", "args": ["acp"]}}

Look-ups answer straight away. A change is sent as a permission request, and only runs if it's allowed, so check that the app asks you. `/docker`, `/linear` and so on ask one model.

## Keys

Linear is connected by signing in, in your browser, the first time it's needed. Whittle can only read, and no key is made. `curl` can use a key you've saved for any other site. Both are kept in the Keychain and only sent to that site.

    whittle connect linear
    whittle connect api.example.com
    whittle disconnect linear

Signing in is OAuth with PKCE, so there's no app secret to steal. GitHub and Supabase are read with `gh` and `supabase`, which have their own.

## Sharing models

`whittle search` lists models people have shared, and `whittle add NAME` adds one. They're listed in `docs/index.json`, which the website shows too. Each stays in its author's GitHub repository, and the list pins it to a commit and the file's SHA-256, so what's added is what was listed, whatever changes there later. Being listed isn't being trusted: it's checked like any other, and every command it has is shown before it's added.

`whittle publish NAME` shares one of yours. It saves the file for you to read first, then, with `gh` and asking before each step, puts it in your public `whittle-models` repository and opens a pull request to list it.


A model is one file, so people can pass them around. `whittle share NAME` saves one, without your own requests. `whittle add FILE` adds one, and so does `whittle add someone/their-models`, for a GitHub repository with models in `models/NAME/model.json`. The ones in `models/` here are added the same way.

`whittle make "answer questions about our releases"` has the larger model on your Mac build one. Any other model or agent can too: `whittle make --brief` prints what to ask it, and `whittle make --draft FILE` checks and scores what it wrote. Either way it's only added if you say so, and nothing is trained.

Every model runs inside a harness, which checks each answer and, where it helps, has the model put it right. `whittle harness NAME` shows one. Code that a model writes is tried out in a sandbox with no network and none of your files, once you've run `whittle setup react`, `elixir`, `rust`, `sql` or `typescript`. Queries are tried in a Postgres made for the purpose, never your own: `whittle tables FILE` tells it what tables you have. What couldn't be checked, it says so.

Components come styled, in a look you can ask for by name: “a login form in the linear style”. `whittle looks` lists them, and `whittle look NAME` prints its rules, for you or any agent to design by. Add your own in `~/.whittle/looks/NAME`, with a `look.css` and a `rules.md`.

Models can take advice from skills, as larger agents do. Whittle comes with `elixir-recipes` and `rust-recipes`, `whittle skill add NAME` copies one you have, and a model whose harness names it is given the part that suits each request. They haven't reliably made the models Whittle uses better so far (the large model got 21 of 24 Rust tasks with `rust-recipes` and 20 without, and 13 and 12 in Elixir), so score yours with and without.

Harnesses can be linked, so several models share one. Whoever makes or changes a model is told which others are linked to it, and those are scored again before it's called ready.

Building one yourself? Read `whittle guide` first, or point your agent at it: it's a skill, in `priv/skills/whittle-model`. `whittle verify FILE` checks a model without adding it.

Adding a model shows every command it has. It can only use `git`, `gh`, `docker`, `kubectl`, `orb`, `supabase` and `curl` (to get an https address), with `jq` to pick out what matters, and anything Whittle doesn't know to be harmless asks first each time.

For Git, say where your repositories are: `whittle folders ~/code`.
