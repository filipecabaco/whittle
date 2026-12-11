# Working on Whittle

The website is built into `docs/` from `site/`, with the models Whittle comes with and `docs/index.json`: `mix run --no-start site/build.exs`. Build it again after changing either.

Read `priv/skills/whittle-model/SKILL.md` before you build or change a model, or connect Whittle to anything that needs an account. `whittle guide` prints it. The rules that matter most:

- **Sign in with OAuth and PKCE**, through `lib/whittle/login.ex`. A key someone pastes is the last resort, for a site that has nothing better.
- **No secrets anywhere**: not in models, code, tests, logs, arguments or the chat. A site that needs a client secret isn't added.
- **Ask for the least**, which is reading.
- **A person agrees** to changes, going online and connecting. Never do it for them.
- Don't loosen a check, or its test, to get a model through. Ask.

Check with `whittle verify FILE` and `mix test`.
