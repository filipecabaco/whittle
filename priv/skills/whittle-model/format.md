# What a draft looks like

One JSON object, and nothing else. This one, which runs commands, is complete:

    {
      "name": "releases",
      "kind": "cli",
      "about": "releases on GitHub",
      "names": ["releases", "changelog"],
      "words": ["release", "releases", "changelog", "version", "shipped"],
      "commands": [
        {"name": "list", "about": "releases there have been", "run": ["gh", "release", "list", "--json", "name,tagName,publishedAt", "-R", "{slug}"]},
        {"name": "notes", "about": "what changed in one release", "target": "release", "run": ["gh", "release", "view", "{target}", "-R", "{slug}"]}
      ],
      "lists": {"release": ["gh", "release", "list", "--json", "tagName", "--jq", ".[].tagName", "-R", "{slug}"]},
      "examples": [["what have we shipped", "list"], ["what changed in v2", "notes"], ["delete the last release", "none"]],
      "tests": [["show me recent releases", "list"], ["notes for v1.4", "notes"], ["publish a release", "none"]]
    }

- `name`: lowercase letters, numbers and dashes. `about`: what it's for, in a few words.
- `format`: leave it out, which means 1, unless the model is only for an iPhone: then it's 2, or it says `{again}` or uses `last`, `pause`, `resume` or `now` of `jobs`: then it's 3, or its lab needs `swiftc`: then it's 4. A Whittle refuses a model in a newer format than it reads, and says to update.
- `names`: words that can only mean this model. Saying one settles it, so leave out words that other things use. `words`: every word that goes with it.
- `commands`: each does one thing. `about` is all the small model sees, so make each plainly different from the rest. Few is better: 2 to 8.
- `examples`: requests as people say them, each with its command's name, or `none` for what it can't do. Three or more for each, and several for `none`. The small model learns from these.
- `tests`: others like them, at least 12: two or more for each command, and three or more for `none`. None may be in `examples`. They're what it's scored on, so make them fair: short, casual and varied, as people really type. They can't be changed later.

## Commands

Each has one of these:

- `run`: a program and its arguments, as a list. No shell, pipes or quotes. Programs: `git`, `gh`, `docker`, `kubectl`, `orb`, `supabase`, `curl`. These must begin:
  - `["git", "-C", "{repo}", …]`
  - `["docker", "--host", "{socket}", …]`
  - `["kubectl", "--context", "{context}", …]`
  - `["supabase", "--agent", "no", …]`
  - `["curl", "https://…"]`, and nothing more. Add `"send": {"query": "query{…}"}` for GraphQL.
- `search`: GitHub, with a kind from the list below.
- `read`: facts about this Mac, with names from the list below. A model for an iPhone (see `"devices"`) reads the phone instead, with these names: battery, disk, memory, uptime, network, thermal, screen, volume, bluetooth, steps, walked, floors, calendar, reminders, sleep, heart, energy, exercise, workouts, photos, taken, screenshots, activity, pressure, lights, indoors, locks, accessories, playing, library, birthdays, focus. Most need the person to allow something on the phone first: Whittle.Readings.Phone.needs/1 says what.
- `own`: a part of Whittle that works the request out itself: `clock` (now, convert, difference, meet, places, save, forget), `jobs` (remind, look, list, last, cancel, pause, resume, now; the last four need `"format": 3`), `actions`, this Mac's controls (volume, louder, quieter, mute, unmute, awake, sleep, screen), or `calc`, sums and unit conversions worked out exactly by the Mac's bc and units (calculate, convert). The command's `name` must be one of those, and it has nothing else, such as `run`.
- `curl`: Whittle's own curl, for an address in the request: `get`, `up`, `headers`, `redirects`, `certificate`, `send` or `save`.

Whittle says which of these only look, whatever the model says. Only what's listed here can be named: the list is `lib/whittle/capabilities.ex`.

Nothing that deletes, resets or runs other programs is allowed. What changes something asks first, so leave those out unless they're what was asked for.

Optional: `"then": ["jq", "FILTER"]` picks out what matters, `fields` keeps some fields of a list, `"ok": [1]` is an exit code that isn't a failure, and `empty` is what to say when there's nothing.

## Places

These are filled in from the request. Nothing else can be.

- `{repo}`: a Git repository on this Mac. `{slug}`: one on GitHub.
- `{target}`: one of a list. The command's `target` names it, and `lists` says how to get it, with one to a line. Or `{id}`, for the number at the start of it.
- `{count}`: a number up to 20, with `"count": true`.
- In `send`: `{text}` for what to look for, and `{issue}` for something like ABC-123. Each must be a whole value.

## Harness

Whittle wraps every model in a harness, which checks each answer before anyone sees it. You needn't write one: a `cli` model's answer must be on its list, and a `writer`'s must be a finished block of code. To add to it:

    "harness": {"hint": "a release is also called a version", "tries": 1}

- `hint`: up to 500 characters a `cli` model is reminded of each time. Try this before more examples.
- `check`: more that an answer must pass. Only these: `listed`, `line`, `emoji`, `command`, `code`, `json`, `lab` (a `writer`'s own lab tries it: see below), `grounded` (every number in it was in the request), `voice` (no word that sounds like a machine), `private` (hides names, keys and addresses, or only keys in code), and `agree` (asked again another way, it says the same, or it doesn't answer). `voice` and `private` are for `text` and `writer`, and `agree` is for all but `writer`.
- `tries`: how often, up to 3, it's told what's wrong and asked again. It costs time, and small models seldom get better at it.
- `finish`: for a `writer`, up to two passes over an answer that's right already: `[{"say": "instructions, up to 3000 characters", "check": ["voice"]}]`. An answer it spoils is left as it was. With `"add": "css"` it writes only CSS, which is put around the component. That can't break it, so it's better than having all of it written again. `{"add": "look"}` needs no `say`: it gets one of Whittle's looks, which is better than a small model's own. `"look": "linear"` says which, unless the request does, as in “in the vercel style”. `whittle guide` lists them.
- `skills`: for a `text` model or a `writer`, up to three skills to take advice from, such as `["rust-best-practices"]`. It's given the one section that suits the request, and, if it gets that wrong, the one that suits what was wrong. Only those on this Mac work: `whittle skills` lists them, and `whittle skill add NAME` adds one. It's scored without them too, so leave them out unless that says they help.
- `like`: another model of the same kind, to link to. This one gets that one's harness, and what it says itself goes on top. A change to that one changes this one too, so whoever scores a new version of it is told how this one does with it.

It only names what Whittle has. The one way a model brings code to check with is its own lab, below.

## One that writes

For something longer, such as JSON made from text, use this instead of commands:

    {
      "name": "contacts",
      "kind": "writer",
      "about": "Turn a signature into contact JSON",
      "size": "medium",
      "instructions": "You turn an email signature into JSON…",
      "harness": {"check": ["json"]},
      "tests": [["name and email from: Ana Lima, ana@example.com", "{\"name\": \"Ana Lima\", \"email\": \"ana@example.com\"}"]]
    }

- `size`: `tiny`, `medium`, or `large`. Use the smallest that passes. `medium` isn't enough for most code. `large` is the default large model, added with `whittle large add`, so it only answers once there is one.
- `ladder`: smaller sizes to try first, such as `["tiny"]`, for a `text` model or a `writer` whose checks would tell when it's wrong. If the smaller one fails its checks, the model's own size answers. Leave it out unless the smaller size gives the same answers as its own: passing the checks isn't enough, as a smaller model often passes them and is still wrong. `whittle retro` finds out.
- `instructions`: short and plain, with a few rules it can follow exactly. `examples` and `notes` (each with `title`, `words` and `text`) are optional. Leave them out unless they score better.
- `tests`: at least 12, each a request and the JSON it should give. A request must say everything its answer holds.

Its harness must check `json`, which is how what it wrote is tried. It needs nothing set up.

## A folder, with a lab

Code is tried by running it, so a model that writes code is a folder that carries what runs it. `elixir`, `rust`, `swift`, `apple`, `sql`, `typescript` and `react` in the shared models, https://github.com/filipecabaco/whittle-models, in `models/NAME/`, are examples.

    NAME/
      model.json   as above, with "lab" and "needs"
      lab/         the program that tries an answer
      skills/      its own skills, each a folder with a SKILL.md, used as if it named them
      tests.json   its tests, each a request and what tries the answer
      README.md    for people, optional

Only model.json must be there.

In model.json, `"lab": "run.mjs"` names the file in `lab/` that's run, `"needs": ["node"]` what runs it (`node` for `.mjs`, `.js` or `.cjs`, `elixir` for `.exs`, and `rustc` too if it compiles Rust, or `swiftc`, Apple's, for Swift, which needs `"format": 4`), and its harness checks `lab`.

The lab gets one line of JSON on stdin, `{"code", "test", "request", "before", "token"}`, and answers on stdout with a line of the token followed straight away by JSON: `{"ok": true}`, `{"ok": false, "why": "what's wrong, for the model to put right"}`, `{"ok": false, "needs": "a library it used"}`, or `{"unsure": true}`. With `"code"` too, that's the answer put right, such as with an import it left out. `test` is from its tests; `before` is the answer it was finishing. Anything else it prints is ignored.

It runs in a sandbox: no network, nothing to read but its own `lab/`, what it needs and the folder it's started in, which is its home and temporary folder and the only place it can write, and only its own programs to start. It has 40 seconds and 2 MB of output.

What's refused in the folder: links, anything that isn't text, files marked to run, other files at the top, a `.sh` or anything else in `lab/` but `.mjs .js .cjs .exs .ex .json .md .txt .sql .css .html`, `Mix.install`, and in `skills/` anything but Markdown. What a lab uses comes from npm only, through a `package.json` with no `scripts`, `bin` or `main` and a `package-lock.json` beside it, and is installed with `npm ci --ignore-scripts` once the person agrees. Don't share `node_modules`.

## One that says something

For a few words, or a paragraph, use `"kind": "text"`, with `instructions`, `examples` and perhaps `size`. It must be one short line, unless it has `"only": "text"`. A test is a request and either what it should say, or JSON such as `{"has": ["Friday"], "not": ["sorry"], "most": 40}`, for what must and mustn't be in it and how many words it may have.

## Being found

Whittle has no models of its own, so what routes a request to a model is in its model.json, under `route`. All of it is optional.

    "route": {"group": "look-up", "about": "the time now, here or somewhere else", "examples": ["what's the hour in oslo"], "plainly": [[["what time", "time is it"], ["{place}"]]]}

- `group`: what `whittle list` shows it under: `look-up` (this Mac), `online`, `words`, `data` or `code`. Without it, a `cli` model is `online`, a `writer` or `command` is `code`, and the rest `words`.
- `about` and `examples`: what the small model that sorts short requests is told it's for, with up to 10 requests. Leave them out and it isn't offered.
- `asks`: up to 20 phrases, of plain words, that leave no doubt, such as `"plain words"` or `"as json"`, for a `text` model or `writer` given something to change after a colon. One the request starts with settles it.
- `plainly`: words that leave no doubt, for any kind of model. What they settle never reaches a model, so say only what's certain, and leave the rest to `about` and `examples`. It's a list of up to 8 rules. A rule is a list of up to 4 groups, and every group must be in the request. A group is a list of up to 24 words or phrases, any one of which will do:

      "plainly": [[["what time", "time is it"], ["{place}"]], [["world clock", "my time zones"]]]

  Each is lowercase letters and digits, up to 4 words and 40 letters, never a pattern. A word of 5 letters or more may be off by one letter, as people type fast, and a phrase is matched word by word. A rule of one group has only phrases of two words or more. In braces is something Whittle finds itself, and only these: `{place}`, a place its clock knows, `{time}`, a time of day such as 3pm, `{address}`, a web address, and `{sum}`, a sum or unit conversion Whittle's calculator reads whole, such as 17*23, 15% of 80 or 5 miles to km, whose own words don't count. `{again}` is a request that opens with how often and then says what to do, such as "every weekday at 9 summarise the news"; it may be a rule on its own, wins over other models' rules, and needs `"format": 3`. A request that also sounds like work on code or text, such as write, fix, explain or compare, is never plain, unless the rule's own words say it. When more than one model's rules match, none settles it. `whittle rules learn` may also add rules of the same kind for a model on the user's Mac, kept apart from model.json and never shared; they're used after the model's own, and dropped when its `route` changes.

A `text` model may also have `requests`, a few more it takes, for the router to learn from, and `score`, how many of its tests were right of how many, such as `[14, 14]`.

## A chain

When a job is two models one after the other, such as getting some JSON and picking from it, make a chain rather than a new model. It's `"kind": "chain"` with `about`, a `route`, and `steps`, 2 to 6 of them, each `{"model": NAME, "request": "what to ask it"}`. Each step is about what the one before gave, as `--file` would give it. In a request, `{request}` is what was asked, `{repo}` an owner/name said in it, and `{data}` a line of what the step before gave. It names nothing else: no commands, and no other chain. Each step runs as that model would alone, so one that changes something asks first. Its tests are a request and `{"has": [...]}`, what the answer must have.

## Working for Whittle

A few models are only words that a part of Whittle asks, such as which field of some JSON a request means. They're `"kind": "tool"`, or `"kind": "command"` for the one that writes jq and curl commands, and say which part with `"own"`: `jq`, `clean`, `screen` or `widget` for a tool, and `shell` for a command. Whittle finds the one that's been added by that, not by its name. A tool says how it's used, in `use`, and has `instructions`, `examples`, and for jq `field` and `fields`, or for clean `labels`. It runs nothing itself.

## Getting in
Every `cli` model says what it needs to get in, in `"access"`. Most need nothing: `"access": "none"`. One that runs a program that's signed in already, such as `gh` or `supabase`, is `"program"`, and Whittle keeps nothing for it: prefer that, where there's such a program. Only one whose `curl` calls an account's API is `"connector"`. Whittle works it out from the commands too, and a model that says otherwise isn't added. A model that uses an account names its connector, by the site's host: `"connector": "api.linear.app"`. That's all it says about getting in. The connector says how what gets in is sent (`header`, `Authorization: ` unless it says otherwise), whether a signed-in program such as `gh` is used, and how the person signs in or makes a key, and Whittle chooses which. Every `curl` command of such a model goes to that host. `whittle connector list` shows the connectors on this Mac; for a site with none, `whittle connector draft HOST` drafts one, for the person to add. Never put a key itself anywhere. An older model may have `"key": "Authorization: "` instead; it still works, but a new one names its connector.
