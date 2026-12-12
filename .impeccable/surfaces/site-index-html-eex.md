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
Constraints: no external requests (self-hosted Archivo and JetBrains Mono, OFL), light and dark, works without JS, install box is a placeholder owned by another agent.
Unresolved: the yaah setup steps; the final install commands.

## Direction contract

THESIS: The page is a block being whittled down. Every request starts as large-model work and is cut back to the smallest size that answers it; the page shows that cut on real requests. It refuses the category default: dark terminal hero beside a headline, a stats band, then rows of same-size cards.

OWN-WORLD: Fresh-cut basswood grounds (pale cut face for reading, a deeper planed-wood band where the world commits), carpenter's-pencil graphite ink, one chalk-line blue for the route and the primary action. Walnut for dark. Corners are 45° knife chamfers, never radii; elevation is tone, never border plus shadow. Archivo, condensed and heavy for display, normal width for reading; JetBrains Mono only for commands, output and numbers.

STORY: A visitor sees a request, watches the sizes it didn't need get shaved off, reads the real answer, and understands the ladder. Then: every model with its score, what's measured, where it plugs in, what asks first, how models are shared. They copy a command.

FIRST VIEWPORT: Left, 5 of 12 columns: headline "Small models for small jobs.", one plain lede, Get started (chalk, primary) and See the models. Right, 7 of 12: the bench, on the wood field: a row of six real requests, the size rail (program, tiny 0.8B, medium 4B, large) as four bars of falling length, the chosen bar in chalk, the bigger ones cut away, then Whittle's own why-line and answer.

FORM: candidate 7 of 7 (whittled basswood), seed:93d120cb13e2e38f. Signature interaction: choosing a request shaves the unneeded bars back with a clip-path cut, once. Raises: from the glaze shelf, every model in one ranked row with its numbers beside it; from the cyclorama, sizes told apart by length and label, never colour alone; from the step row, the size rail never wraps, it scales; from the seedbed, the wood colour owns whole bands, not accents; from the noir one-sheet, two inks only, graphite and chalk.

FINISH: unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance
