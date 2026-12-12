---
name: Whittle
description: Small models for small jobs, on your Mac.
colors:
  cut: "#F5EEDF"
  wood: "#E8D7B0"
  raised: "#FBF8F1"
  sunk: "#EFE5CF"
  grain: "#D3BF94"
  ink: "#1E1B16"
  ink-2: "#5A5040"
  chalk: "#1F45E0"
  on-chalk: "#FFFFFF"
  walnut-cut: "#17130F"
  walnut-wood: "#221B14"
  walnut-raised: "#2E251B"
  walnut-sunk: "#382E22"
  walnut-grain: "#3A3024"
  walnut-ink: "#F1E8D6"
  walnut-ink-2: "#B9AA90"
  walnut-chalk: "#7D97FF"
  walnut-on-chalk: "#17130F"
typography:
  display:
    fontFamily: "Archivo, ui-sans-serif, -apple-system, Helvetica Neue, sans-serif"
    fontSize: "clamp(3.1rem, 7.2vw, 6rem)"
    fontWeight: 820
    lineHeight: 0.9
    letterSpacing: "-0.025em"
    fontVariation: "'wdth' 66"
  headline:
    fontFamily: "Archivo, ui-sans-serif, -apple-system, Helvetica Neue, sans-serif"
    fontSize: "clamp(2.1rem, 4.4vw, 3.6rem)"
    fontWeight: 780
    lineHeight: 0.98
    letterSpacing: "-0.02em"
    fontVariation: "'wdth' 72"
  title:
    fontFamily: "Archivo, ui-sans-serif, -apple-system, Helvetica Neue, sans-serif"
    fontSize: "1.2rem"
    fontWeight: 650
    lineHeight: 1.25
    letterSpacing: "-0.01em"
  lede:
    fontFamily: "Archivo, ui-sans-serif, -apple-system, Helvetica Neue, sans-serif"
    fontSize: "clamp(1.1rem, 1.5vw, 1.3rem)"
    fontWeight: 400
    lineHeight: 1.55
  body:
    fontFamily: "Archivo, ui-sans-serif, -apple-system, Helvetica Neue, sans-serif"
    fontSize: "1.0625rem"
    fontWeight: 400
    lineHeight: 1.6
  label:
    fontFamily: "Archivo, ui-sans-serif, -apple-system, Helvetica Neue, sans-serif"
    fontSize: "0.9375rem"
    fontWeight: 500
    lineHeight: 1.5
  button:
    fontFamily: "Archivo, ui-sans-serif, -apple-system, Helvetica Neue, sans-serif"
    fontSize: "1rem"
    fontWeight: 650
    lineHeight: 1.25
  caption:
    fontFamily: "Archivo, ui-sans-serif, -apple-system, Helvetica Neue, sans-serif"
    fontSize: "0.8125rem"
    fontWeight: 600
    lineHeight: 1.4
  mono:
    fontFamily: "JetBrains Mono, ui-monospace, SF Mono, Menlo, monospace"
    fontSize: "0.875rem"
    fontWeight: 500
    lineHeight: 1.6
rounded:
  none: "0px"
spacing:
  pad: "clamp(20px, 5vw, 56px)"
  band: "clamp(64px, 9vw, 120px)"
  max: "1200px"
  chamfer: "14px"
components:
  button-primary:
    backgroundColor: "{colors.chalk}"
    textColor: "{colors.on-chalk}"
    rounded: "{rounded.none}"
    padding: "0 24px 0 20px"
    height: "48px"
  button-quiet:
    backgroundColor: "transparent"
    textColor: "{colors.ink}"
    rounded: "{rounded.none}"
    padding: "0 24px 0 20px"
    height: "48px"
  chip-request:
    backgroundColor: "transparent"
    textColor: "{colors.ink-2}"
    rounded: "{rounded.none}"
    padding: "7px 12px"
  chip-request-selected:
    backgroundColor: "{colors.chalk}"
    textColor: "{colors.on-chalk}"
  panel:
    backgroundColor: "{colors.raised}"
    rounded: "{rounded.none}"
    padding: "clamp(20px, 2.4vw, 32px)"
  code-block:
    backgroundColor: "{colors.sunk}"
    textColor: "{colors.ink}"
    typography: "{typography.mono}"
    padding: "16px 18px"
  nav:
    backgroundColor: "{colors.wood}"
    textColor: "{colors.ink-2}"
    padding: "14px clamp(20px, 5vw, 56px)"
---

# Design System: Whittle

## Overview

**Creative North Star: "Whittled basswood"**

Whittle cuts a job down to the smallest model that can do it. The look does the same: a fresh-cut wood face, carpenter's-pencil graphite, and one chalk-line blue that marks the route a request took. Nothing is rounded, nothing floats on a shadow. Edges are cut square or chamfered at 45°, and depth comes from tone, the way a planed face sits next to a fresh cut.

The page is dense with real data: requests, the model that took them, pass counts, commands you can copy. Type does the hierarchy work. A condensed, heavy Archivo carries headlines; plain Archivo carries reading; JetBrains Mono is kept for anything you would type or anything that is a number from a run.

The walnut theme is its own set of steps from the same wood, not an inversion. Light and dark are both first class.

**Key Characteristics:**
- Wood grounds, graphite ink, one blue.
- Square and 45° chamfered corners; no radius anywhere.
- Elevation by tone only; no drop shadows.
- Condensed heavy display, plain body, mono only for code, output and numbers.
- Motion only where something is cut away.

## Colors

Two wood tones for ground, graphite for ink, and one chalk-line blue.

### Primary
- **Chalk line** (chalk): the route a request took on the size rail, the model that took it, the prompt `$`, links, the primary button, focus rings and text selection. Walnut uses walnut-chalk so it reads on the dark ground.

### Neutral
- **Fresh cut** (cut): the reading ground for most of the page.
- **Planed wood** (wood): whole bands where the page commits: the hero, the nav, the measured section, sharing. Never a small accent.
- **Raised** (raised): panels that sit on wood (the request bench, chart cards, shared model cards).
- **Sunk** (sunk): answers and commands set into a panel or band.
- **Grain** (grain): hairlines, table rules, outline borders, the empty track of a bar.
- **Graphite** (ink): all text, 3px section rules, the smaller-size bar in a chart pair, the inverted install band.
- **Soft graphite** (ink-2): secondary text, captions, labels, the "less" series in charts.

### Named Rules
**The One Chalk Rule.** Chalk marks the route and the one action. Rule numbers, step numbers, big figures, tool names and bullets are graphite. If two chalk things compete in one view, one of them is wrong.

**The Whole Band Rule.** Wood owns whole regions edge to edge. It never shows up as a tag, pill or highlight.

**The Text Is Ink Rule.** Values, labels and legends in charts stay in ink colors; a colored mark beside them carries the series.

## Typography

**Display Font:** Archivo variable (with ui-sans-serif, -apple-system, Helvetica Neue)
**Body Font:** Archivo variable, normal width
**Label/Mono Font:** JetBrains Mono variable (with ui-monospace, SF Mono, Menlo)

Both fonts are SIL Open Font License 1.1 and ship from `site/assets/fonts/` with their license files. No font is loaded from a CDN.

**Character:** a condensed, heavy grotesk that looks cut rather than set, next to a mono that is plainly a terminal.

### Hierarchy
- **Display** (820, clamp(3.1rem, 7.2vw, 6rem), 0.9): the hero line only. Width 66%, word spacing 0.14em so the spaces survive the squeeze.
- **Headline** (780, clamp(2.1rem, 4.4vw, 3.6rem), 0.98): section titles. Width 72%, word spacing 0.1em. Integration names use the same face at clamp(1.7rem, 2.6vw, 2.2rem).
- **Title** (650, 1.2rem, 1.25): sub-heads, group names, card titles.
- **Lede** (400, clamp(1.1rem, 1.5vw, 1.3rem), 1.55): the sentence under a headline, soft graphite, max 32 to 40em.
- **Body** (400, 1.0625rem, 1.6): reading text.
- **Label** (500, 0.9375rem): nav, table cells, captions.
- **Button** (650, 1rem): button labels, and the model that took a request.
- **Caption** (600, 0.8125rem): chart column headers, rail state ("takes it"); copy buttons go down to 0.75rem.
- **Mono** (500, 0.875rem, 1.6): commands, model names, answers, pass counts. Numbers use tabular figures.

### Named Rules
**The Mono Means Real Rule.** JetBrains Mono is for something you can type or something a run produced. Never for decoration, labels or headings.

**The Big Number Rule.** A headline figure ("15 of 20") is set in the display face, condensed, in graphite, with its sentence beside it.

## Layout

Content sits in a 1200px column with side padding clamp(20px, 5vw, 56px). Sections are full-width bands with clamp(64px, 9vw, 120px) of vertical room; the band's background changes, the column does not. Most sections are a 5fr/7fr split: the headline and lede on the left, the evidence on the right.

Under 1000px the split stacks and the nav links become a horizontally scrolling row under the wordmark. Under 640px tables become two-row grids (name and score on top, what it does below), chart pairs stack, request chips scroll sideways and the copy button moves above its command.

## Elevation & Depth

There are no shadows. Depth is tone: raised sits lighter than wood, sunk sits darker than raised. In walnut the same order holds (raised and sunk are both lighter than the wood band), so panels and chamfers stay visible in the dark.

**The Tone Not Shadow Rule.** If something needs to stand up, change its tone. Never add a box-shadow for depth. The only inset shadow in the system is the 1.5px outline of the quiet button.

## Shapes

Corners are square (0px radius) everywhere. The one exception is the 45° chamfer cut off the top-right corner with `clip-path`: 12px on the primary button, 14px (chamfer) on chart cards and shared model cards, 28px on the request bench. The wordmark and the mark use the same cut: a block with its top-right corner taken off, and the chip that came off it in chalk.

Rules are 1px grain for rows and 3px graphite to open a section or group.

**The One Corner Rule.** Only the top-right corner is ever cut, always at 45°. No rounding, no other corner.

## Components

### Buttons
- **Shape:** square, top-right chamfer of 12px on the primary.
- **Primary:** chalk fill, on-chalk text, 650 weight, min-height 48px, padding 0 24px 0 20px.
- **Hover / Focus:** rises 2px over 0.25s on the house ease; focus is a 2px chalk outline at 3px offset.
- **Quiet:** transparent with a 1.5px graphite inset outline, graphite text, no chamfer.

### Chips
- **Style:** request chips are transparent with a 1px grain border, soft graphite text, single line with ellipsis.
- **State:** selected is a chalk fill with on-chalk text. They behave as tabs (arrow keys, Home, End).

### Cards / Containers
- **Corner Style:** top-right chamfer, everything else square.
- **Background:** raised, on a wood band.
- **Shadow Strategy:** none; see Elevation & Depth.
- **Border:** none on panels; shared model cards in the gallery use the same chamfer.
- **Internal Padding:** clamp(20px, 2.4vw, 32px).

### Inputs / Fields
- **Style:** the gallery search is square, 1px grain border, cut-colored ground.
- **Focus:** 2px chalk outline.

### Navigation
- Sticky wood bar with a grain hairline under it. Wordmark left; five section links in soft graphite (label size, 500) that turn graphite on hover; theme toggle and GitHub at the end. Under 1000px the links wrap to their own scrolling row.

### Size rail (signature)
Four rungs (Program, Tiny, Medium, Large) with their sizes in mono. When a request is chosen, the rung that took it fills chalk and says "takes it", smaller rungs dim, and larger rungs are shaved away with a `clip-path: inset(0 100% 0 0)` transition (0.8s, house ease), leaving a grain hairline where the wood was. Reduced motion skips the transition.

### Tally table
One row per model: name in mono, size pips (four 6x11px bars, filled graphite up to the size), what it does, and its pass count in mono with "blind" or "own tests" underneath. Columns are fixed (name 11rem, needs 9rem, score 7rem) so every group lines up.

### Chart pair
A table with a visible header naming both sizes. The smaller size is a soft graphite bar, the larger a chalk bar, each followed by its "N of M" count in mono. Bars are 14px tall and square.

## Do's and Don'ts

### Do:
- **Do** use real requests, real answers and real pass counts. If a number isn't from a run, it doesn't go on the page.
- **Do** keep chalk to the route and the one main action per view.
- **Do** cut corners only top-right at 45° with `clip-path`.
- **Do** show depth by tone: raised on wood, sunk in raised.
- **Do** design the walnut theme as its own steps; check panels still separate from their band.
- **Do** ship fonts and images from the repo. The site makes no third-party requests.

### Don't:
- **Don't** round corners or add drop shadows.
- **Don't** use chalk for numbers, bullets, icons or headings.
- **Don't** use mono for labels or decoration.
- **Don't** add a second accent color, gradients, or series colors beyond graphite and chalk.
- **Don't** use whimsy: no mascots, moods or invented metrics.

## Brand assets

- `site/assets/brand/wordmark.svg` and `wordmark-on-dark.svg`: the lowercase "whittle" wordmark, drawn as chamfered polygons, with the mark in front. Use it as the only name treatment; in running text the name is "Whittle", capital W.
- `site/assets/brand/mark.svg`: the block with its top-right corner cut, and the chalk chip that came off it.
- `site/assets/brand/favicon.svg` (switches with the color scheme), `favicon.ico`, `apple-touch-icon.png`.
- `site/assets/brand/app-icon.svg`: the mark on planed wood, 512px. Rendered to `raycast/assets/whittle.png` in whittle-apps.
- `site/assets/og.png`: the 1200x630 social card, made from `site/og-card.html`.
