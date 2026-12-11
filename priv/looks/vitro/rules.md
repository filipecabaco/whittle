# vitro

Vitro's own, from its design system. Ink on warm dark stock, like a printed instrument. Always dark.

- One hue, 70 (a warm brown), for everything. Ground oklch(0.13 0.008 70), raised oklch(0.25 0.009 70), lines oklch(0.28 0.010 70), text oklch(0.96 0.012 70), quiet text oklch(0.72 0.010 70). Never blue-black, and never green on black.
- The only colour is oklch(0.62 0.17 28), and it only ever means something failed. Small text in it needs 0.68 to be read.
- State is brightness: live is brightest, idle is dim. No green for good or amber for busy.
- Space Mono, 400 and 700, and no second typeface. Titles get tighter (-0.04em) as they get bigger.
- No rounded corners and no shadows, anywhere. Edges are hairlines.
- Dividers are dotted, not solid.
- Links are underlined, never coloured. Buttons keep their size whatever's written in them.
- Motion is 150 to 250ms, only opacity and transform, only to show a change of state.
- Copy is plain and concrete, with no em dashes. Show numbers as they are, the bad ones too. An empty state says how to fill it.
