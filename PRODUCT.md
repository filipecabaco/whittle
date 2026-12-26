# Product

<!-- impeccable:product-schema 1 -->

<!-- Written without an interview: the agent that wrote it had no way to ask the owner.
     Lines marked (inferred) come from the repository and the owner's brief, not from the owner. -->

## Platform

web (the website in `site/`, built into `docs/`). The product itself is a macOS command-line tool.

## Users

Developers on Apple-silicon Macs who already use a coding agent (Claude Code, opencode or another MCP agent; yaah, Zed or another ACP app), and who are tired of spending a large model, or tokens, on small questions. (inferred from README, `whittle mcp` instructions and the integrations)

## Product Purpose

Whittle is a harness for local AI. Its agents are models of different sizes (tiny, medium and large), each tuned on the Mac for its own job, and they get better as they're used. It answers what doesn't need a large model with a program, a 0.8B model or a 4B model on the Mac, and hands the rest to a large model that Whittle starts on the Mac when it's wanted. It ships no models: every one is added with `whittle add`, the starter set from the shared models in whittle-models. Success is a request answered by the smallest thing that gets it right, with nothing leaving the Mac.

## Positioning

It decides per request which size is enough, says why, and checks every answer in a harness before anyone sees it. It goes up a size only when a program shows an answer was wrong. It isn't tied to one app: it works through ACP, MCP and an OpenAI-style `/v1` address. The site talks about that idea and shows no scores or figures; the README says when a small model passed its checks and was still wrong.

## Operating Context

- Terminal first: `whittle run` (`--why` says which model would take it; it runs commands too), `whittle list`, `whittle show NAME`.
- From other tools: `whittle mcp` (a tool for each small model, `small_model`, `local_agent`, `calculate`, `pick_model`, `list_models`, `stop_large_models`, `expand` for long results, `eval_brief` and `eval_check`, the shared memory, `web_search` and `web_fetch`), `whittle acp` (an agent for ACP apps such as yaah and Zed; the large model takes what no small model does, through the app's files, terminal, MCP tools and the web, and hands narrow steps to small models with its `specialist` tool), and `whittle attach opencode` or `pi` (Whittle's large models as their provider, through `whittle serve`'s `/v1`, which starts on its own and lets a small model answer first when it's sure). Apps are a separate project, Whittle Assistant (whittle-assistant). The site shows it in one section, with screenshots and a link to its own site, and doesn't install it.
- Engines: tiny and medium run on MLX by default, or llama.cpp, splash or any OpenAI-style server on the Mac (`whittle engine`). Large models are added with `whittle large add` on any of those, and there are none until someone adds one. Several can be added; one is loaded at a time, and stays loaded until it's unused for an hour (`whittle engine idle`).
- Deciding: one decision for every way a request comes in (`lib/whittle/coordinator.ex`). Rules first, then rules learned here, then the medium model says which helper a short request is for. The orchestrator, off at first, has the medium model ask several specialists when Whittle isn't sure, and can split look-ups between agents over ACP.
- Settings: `whittle settings` shows them all, each with its command: `whittle engine`, `whittle large`, `whittle websearch` (DuckDuckGo, or your SearXNG), `whittle folders` (where Git repositories are), `whittle orchestrator`, `whittle serve specialists` and `whittle stats`. The TUI (`whittle` on its own) changes most of them.
- Sharing: the shared models are in https://github.com/filipecabaco/whittle-models, whose CI publishes the index at https://filipecabaco.github.io/whittle-models/index.json; `whittle search`, `whittle add`, `whittle publish`, and `whittle models check` and `pin` for that repository's CI. A model that writes code is a folder with its own lab, which tries what it writes in a sandbox, its own skills and tests. Adding one asks first, in a terminal.
- Looking back: `whittle retro`, which also lists the requests no model took, to teach a model, start a new one, or forget. `whittle stats` shows what Whittle did, and `whittle eval` compares large models.

## Capabilities and Constraints

- macOS on Apple silicon only.
- Models run with the network off, in a sandbox.
- A person agrees to anything that changes something, goes online, or connects an account. Another model can't agree for them.
- Training is narrow. A model's words are never trained. `whittle train NAME` teaches the tiny model that reads a request for `schedule`, `timezone`, `curl` or `maths`, and `whittle orchestrator teach` teaches the medium model that asks the specialists, both on this Mac.
- Installed with `docs/install.sh`, which downloads the latest GitHub release and checks its SHA-256.
- The repository is public. The site is served by GitHub Pages from `docs/` at https://filipecabaco.github.io/whittle/.

## Brand Commitments

- Name: Whittle, written with a capital W in prose, `whittle` when it's the command.
- Voice: short, plain words, no hype. Say what it does and with what numbers. No "seamless", "robust", "leverage", "empower", "unlock", "delve", and none of the words in `priv/voice.txt`.
- Concrete data, not whimsy. Real models, real commands, real numbers from the repository. The owner rejected cute or mood features.
- Visual taste (from the owner): current newer-startup developer-tool sites, with a point of view; not Carbon or GOV.UK, and not bland. Precise and readable.

## Evidence on Hand

- The starter set: `models/*/model.json` in whittle-models, shared like any other model and offered by `whittle setup`, shown by `whittle list` once added (`lib/whittle/decide.ex`). Whittle has no models of its own.
- Shared models: whittle-models' index, https://filipecabaco.github.io/whittle-models/index.json.
- Measured numbers in README.md (the site shows no figures, only real commands and output): routing (15 of 20 right, 1 wrong, 18 of 20 left alone), the ladder experiment (tiny got 16, 8 and 9 right against medium's 20, 14 and 14).
- Real command output, captured on 2026-12-11 from this repository: `whittle run --why` and `whittle run` for timezone, to-json, triage and plain.
- No testimonials, users, customers, download counts or benchmarks beyond the above. Don't invent any.

## Product Principles

1. The least work that answers it. A program before a model, a small model before a large one.
2. Measured, not promised. Every number comes from a run someone can repeat.
3. Nothing leaves the Mac unless a person says so.
4. Say what couldn't be checked.

## Accessibility & Inclusion

No product-specific standard was given. The site follows WCAG 2.2 AA: contrast, keyboard use, reduced motion. (inferred)
