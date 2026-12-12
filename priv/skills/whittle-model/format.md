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
- `read`: facts about this Mac, with names from the list below.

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
- `check`: more that an answer must pass. Only these: `listed`, `line`, `emoji`, `command`, `code`, `react` (it compiles and appears), `usable` (everyone can use it, such as with a screen reader), `style` (nothing about its look is a clear fault), `elixir` (it compiles and passes any tests it has), `rust` (the same), `typescript` (the same, with strict types), `sql` (Postgres can run it), `json`, `grounded` (every number in it was in the request), `voice` (no word that sounds like a machine), `private` (hides names, keys and addresses, or only keys in code), and `agree` (asked again another way, it says the same, or it doesn't answer). `voice` and `private` are for `text` and `writer`, and `agree` is for all but `writer`.
- `tries`: how often, up to 3, it's told what's wrong and asked again. It costs time, and small models seldom get better at it.
- `finish`: for a `writer`, up to two passes over an answer that's right already: `[{"say": "instructions, up to 3000 characters", "check": ["same", "style"]}]`. `same` is that no word or control changed. An answer it spoils is left as it was. With `"add": "css"` it writes only CSS, which is put around the component. That can't break it, so it's better than having all of it written again. `{"add": "look", "check": ["same", "style"]}` needs no `say`: it gets one of Whittle's looks, which is better than a small model's own. `"look": "linear"` says which, unless the request does, as in “in the vercel style”. `whittle looks` lists them.
- `skills`: for a `text` model or a `writer`, up to three skills to take advice from, such as `["rust-best-practices"]`. It's given the one section that suits the request, and, if it gets that wrong, the one that suits what was wrong. Only those on this Mac work: `whittle skills` lists them, and `whittle skill add NAME` adds one. It's scored without them too, so leave them out unless that says they help.
- `like`: another model of the same kind, to link to. This one gets that one's harness, and what it says itself goes on top. A change to that one changes this one too, so whoever scores a new version of it is told how this one does with it.

It only names what Whittle has. A model never brings code to check with.

## One that writes

For something longer, such as a component, use this instead of commands:

    {
      "name": "forms",
      "kind": "writer",
      "about": "Write React forms",
      "size": "medium",
      "instructions": "You write React 19 forms…",
      "harness": {"check": ["react"]},
      "tests": [["a form with an Email field and a Join button", "render(React.createElement(App)); screen.getByLabelText('Email'); screen.getByRole('button', {name: 'Join'})"]]
    }

- `size`: `tiny`, `medium`, or `large`. Use the smallest that passes. `medium` isn't enough for most code. `large` is the default large model, added with `whittle large add`, so it only answers once there is one.
- `ladder`: smaller sizes to try first, such as `["tiny"]`, for a `text` model or a `writer` whose checks would tell when it's wrong. If the smaller one fails its checks, the model's own size answers. Leave it out unless the smaller size gives the same answers as its own: passing the checks isn't enough, as a smaller model often passes them and is still wrong. `whittle retro` finds out.
- `instructions`: short and plain, with a few rules it can follow exactly. `examples` and `notes` (each with `title`, `words` and `text`) are optional. Leave them out unless they score better.
- `tests`: at least 12, each a request and code that tries what was written. A request must say every name, word and label its test looks for. It's run in a sandbox, with no network or files.

Its harness's `check` says which lab it's scored in. Someone sets each up once, with `whittle setup NAME`. A test is:

- `react`: JavaScript with `App`, `React`, `render`, `screen`, `user`, `fireEvent`, `within`, `waitFor`, `act`, `assert` and `sleep`
- `elixir`: Elixir, with ExUnit's assertions, such as `assert Stack.pop([1]) == {1, []}`. Only what comes with Elixir can be used.
- `rust`: the inside of a test function, such as `assert_eq!(add(1, 2), 3);`. Only the standard library can be used.
- `typescript`: TypeScript, with `assert` from `node:assert/strict`, and `await sleep(ms)`, such as `assert.equal(add(1, 2), 3);`. Only what comes with Node can be used.
- `json`: the JSON it should give. This needs nothing set up.
- `sql`: JSON, such as `{"before": "create table t (n int); insert into t values (1)", "rows": [[1]]}`. `rows` is what it should give, or what the query in `after` should, once it's been run. It's a Postgres made for the test, never a real one.

## One that says something

For a few words, or a paragraph, use `"kind": "text"`, with `instructions`, `examples` and perhaps `size`. It must be one short line, unless it has `"only": "text"`. A test is a request and either what it should say, or JSON such as `{"has": ["Friday"], "not": ["sorry"], "most": 40}`, for what must and mustn't be in it and how many words it may have.

## Getting in
A site that needs an account has `"key": "Authorization: "` in the model, or however the site wants it sent. Never put a key itself anywhere. Such a model goes to one site.
