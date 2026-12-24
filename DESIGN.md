---
name: Whittle
description: Small models for small jobs, on your Mac.
colors:
  ground: "#FFFFFF"
  band: "#F5F5F7"
  raised: "#FFFFFF"
  sunk: "#F5F5F7"
  line: "#D9D9DE"
  ink: "#1D1D1F"
  ink-2: "#63636A"
  blue: "#0066CC"
  action: "#0071E3"
  on-blue: "#FFFFFF"
  chip: "#007AFF"
  deep: "#1D1D1F"
  on-deep: "#F5F5F7"
  ground-dark: "#161617"
  band-dark: "#1E1E20"
  raised-dark: "#2A2A2D"
  sunk-dark: "#232326"
  line-dark: "#3A3A3E"
  ink-dark: "#F5F5F7"
  ink-2-dark: "#A1A1A8"
  blue-dark: "#5AA9FF"
  chip-dark: "#0A84FF"
  deep-dark: "#000000"
typography:
  display:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, system-ui, Helvetica Neue, sans-serif"
    fontSize: "clamp(2.6rem, 5.2vw, 4.4rem)"
    fontWeight: 700
    lineHeight: 1.05
    letterSpacing: "-0.026em"
  headline:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, system-ui, Helvetica Neue, sans-serif"
    fontSize: "clamp(1.8rem, 3.2vw, 2.75rem)"
    fontWeight: 700
    lineHeight: 1.1
    letterSpacing: "-0.022em"
  title:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, system-ui, Helvetica Neue, sans-serif"
    fontSize: "1.2rem"
    fontWeight: 650
    lineHeight: 1.25
    letterSpacing: "-0.01em"
  body:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, system-ui, Helvetica Neue, sans-serif"
    fontSize: "1.0625rem"
    fontWeight: 400
    lineHeight: 1.6
  mono:
    fontFamily: "ui-monospace, SF Mono, SFMono-Regular, Menlo, monospace"
    fontSize: "0.875rem"
    fontWeight: 500
    lineHeight: 1.6
rounded:
  code: "12px"
  card: "16px"
  panel: "20px"
  pill: "999px"
spacing:
  pad: "clamp(20px, 5vw, 56px)"
  band: "clamp(64px, 9vw, 120px)"
  max: "1200px"
components:
  button-primary:
    backgroundColor: "{colors.action}"
    textColor: "{colors.on-blue}"
    rounded: "{rounded.pill}"
    padding: "0 22px"
    height: "46px"
  panel:
    backgroundColor: "{colors.raised}"
    rounded: "{rounded.panel}"
    padding: "clamp(20px, 2.4vw, 30px)"
  code-block:
    backgroundColor: "{colors.sunk}"
    textColor: "{colors.ink}"
    rounded: "{rounded.code}"
    typography: "{typography.mono}"
    padding: "16px 18px"
---

# Design System: Whittle

## Overview

Whittle runs on a Mac, and looks like it belongs there: the system's own type, white and light grey, near-black text and one blue. The sites, Whittle Assistant, the icons and the terminal's accent all use it.

The pages are dense with real things: requests, the model that took them, what it answered, commands you can copy. No scores and no invented figures.

Light and dark are both first class. Dark is its own set of steps, not an inversion.

## Colors

- **Ground**: the page. **Band**: every other section, edge to edge. A band is never a tag or a highlight.
- **Raised**: a card on a band. **Sunk**: an answer or a command, set into a card or the page.
- **Line**: hairlines, 1px.
- **Ink** is all text; **ink-2** is captions and what matters less.
- **Blue**: links, focus, the prompt `$`, and the model that took a request. **Action**: the one main button, and the request that's chosen. White on it is 4.7 to 1.
- **Chip**: only the logo's chip. It's macOS's own blue, too light for text on white.
- **Deep**: the install section, dark in both themes.

**One blue.** It marks the route and the one action. Numbers, bullets and headings are ink. If two blue things compete in one view, one is wrong.

In the terminal, blue-dark is the accent, or the nearest of 256 colours.

## Typography

The system's font (San Francisco on a Mac) and its mono. No font files, and none from a CDN.

Weight and size make the hierarchy: 700 for display and headlines, set slightly tight, 650 for titles, 400 for reading. Text is at most about 40em wide.

**Mono means real.** It's for something you can type or something a run produced, never for labels or decoration.

## Layout

A 1200px column with side padding of clamp(20px, 5vw, 56px). Sections are full-width bands with clamp(64px, 9vw, 120px) of room; the background changes, the column doesn't. Most are a 5fr/7fr split: the words on the left, the evidence on the right.

Under 1000px the split stacks and the nav's links become a row that scrolls sideways. Under 640px tables become two-row grids, request chips scroll sideways and the copy button moves above its command.

## Depth and shape

- Rounded: 12px for code and answers, 16px for cards, 20px for the request bench, a pill for buttons and chips.
- Two things are lifted with a soft shadow (`--lift`): the request bench and pictures of the app. Everything else is told apart by tone.
- The nav is see-through with a blur, so the page passes under it.

## Components

- **Primary button**: action fill, white, 600, 46px high. **Quiet button**: a light grey fill, ink text. Hover darkens the fill; nothing moves.
- **Request bench**: requests as pill tabs (arrow keys, Home, End) over one card, with the command, why Whittle took it that way, the model in blue and the answer sunk below.
- **Tables and lists**: hairlines between rows, no boxes. No scores.
- **Shared model card**: name in mono, what it does, who made it, and the command to add it.

## Whittle Assistant

On a Mac its pages use `mac.css`: the system's colours, controls and the accent picked in System Settings, with Liquid Glass behind the sidebar on macOS 26. The iPhone app and narrow windows use this palette through `kit.css`.

## Do and don't

- **Do** use real requests and real answers, from runs.
- **Do** check each card still separates from its band in dark.
- **Do** keep everything in the repo. The sites make no requests to anyone else.
- **Don't** add a second accent, or use blue for numbers, icons on the page or headings.
- **Don't** put a card in a card, or a shadow on everything.
- **Don't** use mascots, moods or invented metrics.

## Brand assets

In `site/assets/brand/`:

- `mark.svg`: a block with its top right corner whittled off at 45°, and the blue chip that came off it. Corners are slightly rounded.
- `wordmark.svg` and `wordmark-on-dark.svg`: the mark with "Whittle", in the system's font. In running text the name is "Whittle", capital W.
- `favicon.svg` (follows light and dark), `favicon.ico`, `apple-touch-icon.png`.
- `app-icon.svg` and `app-icon-dark.svg`: the mark on white and on dark grey, 512px. whittle-assistant renders its icons from them.
- `../og.png`: the 1200x630 social card, made from `site/og-card.html`.

The assistant's and whittle-models' sites have copies of the icons.
