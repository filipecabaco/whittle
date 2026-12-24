---
version: 1
slug: "site-index-html-eex"
primary_target: "site/index.html.eex"
related_targets: ["site/style.css","site/app.js"]
---

# Surface: the Whittle website (site/index.html.eex, built into docs/)

Mode: Persuade. A developer lands from a link, decides whether Whittle is worth installing, and either copies a command or browses models.

Audience and job: developers on Apple-silicon Macs who use a coding agent and a local large model. They need to see, within a viewport, that small jobs get answered by small local models, with real output.
Proof on hand: real `whittle run --why` / `whittle run` output (captured 2026-12-11), `whittle list` scores, docs/index.json, measured numbers in README. Nothing else; invent no users, timings or benchmarks.
Constraints: no external requests (the system's fonts, no font files), light and dark, works without JS, install box is a placeholder owned by another agent.
Unresolved: the yaah setup steps; the final install commands.

## Direction contract

THESIS: Whittle runs on a Mac and looks like it belongs there. The page shows real requests, the model that took each, and what it answered.

LOOK: DESIGN.md. System type, white and light grey bands, near-black text, one blue for the route and the main action. Rounded cards and pill buttons; only the request bench and pictures of the app are lifted. Dark is its own set of steps.

STORY: A visitor sees a request, who took it and the real answer, and understands the ladder. Then the agents, how to make and share one, where it plugs in, and the install command.

FIRST VIEWPORT: Left, 5 of 12 columns: the headline, one plain lede, Get started and See the starter agents. Right, 7 of 12: the request bench on a grey band.
