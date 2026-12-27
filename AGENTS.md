# Working on Whittle

Read `priv/skills/whittle-model/SKILL.md` before you build or change a model, or connect Whittle to anything that needs an account. `whittle guide` prints it. The rules that matter most:

- **Sign in with OAuth and PKCE**, through `lib/whittle/login.ex`, from the site's connector (`whittle connector draft HOST`). A key someone pastes is the last resort, for a site that has nothing better.
- **No secrets anywhere**: not in models, code, tests, logs, arguments or the chat. A site that needs a client secret isn't added.
- **Ask for the least**, which is reading.
- **A person agrees** to changes, going online and connecting. Never do it for them. The one exception is `whittle mcp`'s `web_search` and `web_fetch`: they're always offered, since the agent using them is already working for the person, and they fail at once when the Mac isn't online. In auto mode, which is on unless the person turned it off, only what `lib/whittle/danger.ex` picks out asks. Never turn it back on for them, and don't use it where nobody just asked.
- Don't loosen a check, or its test, to get a model through. Ask.
- **Never cut anything without saying so.** Text a model or a person will use is given whole, refused, or cut with a line that says how much is missing. Use `Whittle.Long` for small models, `Whittle.Large.Fit` for large ones and `Whittle.Refs` to keep the rest. An answer that stopped at its limit, or a stream that broke, isn't an answer.
- A change to what `whittle acp` or `whittle run --json` takes or gives can break Whittle Assistant. Its `cli/test/together_test.exs` runs the two together: `WHITTLE_SOURCE=PATH mix test --only whittle`.

Check with `whittle verify FILE` and `mix test`.

## The website

The site is built into `docs/` from `site/`, with the starter set and the shared models from the index that https://github.com/filipecabaco/whittle-models publishes, so it goes online: `mix run --no-start site/build.exs`, to look at it locally. CI builds it again and puts it on GitHub Pages on every push to main, so what it builds isn't committed. The examples in `site/build.exs` are real output; replace them with new runs, never with made-up answers.

`DESIGN.md` has the palette, type, shapes and components. `PRODUCT.md` says who the site is for. The logo, favicons and app icon are in `site/assets/brand/`; whittle-assistant renders its icons from `app-icon.svg`. The social card `site/assets/og.png` is a screenshot of `site/og-card.html` (its first line says how). The font is the system's: there are no font files, and none from a CDN.

## Writing

Write the way you'd explain it to a colleague: short sentences, plain words, the actual command or number. No hype words like "seamless" or "powerful", and no lists of three for rhythm. If the code doesn't do it, don't write it.

## Releasing

Every push to main is a release. Once the tests pass, CI packs Whittle with the Ampoule in `mise.toml` and releases it as `v0.1.N`, where N is the CI run number, with its SHA-256, which `docs/install.sh` checks. Nothing is tagged by hand.

## Models

Whittle ships no models. The shared ones, the starter set included, are in https://github.com/filipecabaco/whittle-models, whose CI checks them with `whittle models check` and publishes the index with `whittle models pin` (`lib/whittle/collection.ex`), so the checks live here, once. The tests use a fixed copy of the models they need, in `test/fixtures/models`; don't change it to make a test pass, and don't follow changes in whittle-models unless a test needs them. `docs/index.json` is the list Whittle 0.1.4x and before read: keep it as it is. `priv/router`, `priv/shell` and `priv/orchestrator/compound.json` score Whittle's own routing against whichever models are added, so they stay here, and name models by their names in whittle-models.
