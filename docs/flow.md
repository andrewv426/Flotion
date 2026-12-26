# Flow language reference

Flow is Flotion's text language for figures and diagrams. You declare what exists and what changes at each step; Flotion chooses positions, colors and sizes so every figure shares one visual system.

Every figure is checked before it is saved. Problems come back one per line (`line N: problem`), with a suggested fix or "did you mean" where one can be guessed.

## Shared rules

- The first non-empty line picks the form. Without a registered form header, the source is an ordinary `flow` graph.
- Ids start with an ASCII letter or `_`, followed by letters, digits, `_`, or `-`.
- `:` gives a label (`id: Label`). `=` gives a number, range, or list of numbers (`Sleep = 8`). `id: Label = 8` gives both. `Sleep: 8` sets the label to `"8"`.
- `unit GB` names the unit shown after every number.
- Ranges are `a..b`. Numbers may be negative or decimal. `NaN`, infinity, and values with magnitude above `1e12` are rejected.
- Lists are separated by commas.
- `# ` starts a comment outside quotes.
- `step "Title": caption` starts a step. Shared verbs are `focus`, `tag`, `mark`, `set`, `hide`, and `show`. `send` belongs to `flow` and `sequence` only.
- In item-based forms, `mark`, `focus`, and `tag` may also appear before the first step to describe the starting picture (including still figures with no steps).
- Something declared inside a step appears at that step.
- Tones are `accent`, `good`, `warn`, `bad`, `muted`, and `none` (which clears a tone).
- All text from the source is rendered through `textContent` in the player; SVG paths and coordinates are produced only by Flotion.

## `flow right` and `flow down`

Layered directed graphs of nodes, arrows, and groups.

```flow
flow right
browser: Browser {shape: pill}
api: API
db: Postgres {shape: database}
browser -> api: GET /notes
api -> db: query
step "Request": The browser sends a request to the API.
  send browser -> api: GET /notes
step "Query": The API reads the notes from Postgres.
  focus api, db
  send api -> db: SELECT
  tag db: rows returned
  mark db: good
```

- Shapes: `box` (default), `pill`, `circle`, `diamond`, `database`.
- Edge attributes: `{type: forward|backward|bidirectional|undirected, style: solid|dashed}`.
- Chains: `a -> b -> c`.
- Groups: `group id "Title" { ... }`.
- Limits: 80 nodes, 200 edges, 60 steps.

## `plot pie`

Parts of a whole as slices of a circle. Slices keep source order, start at 12 o'clock, and proceed clockwise.

```flow
plot pie
unit h
Sleep = 8
Class = 5
Study = 4
Other = 7
mark Study: accent
```

Slices can also animate across steps with `set`, `tag`, `focus`, `hide`, and `show`.

```flow
plot pie
unit h
sleep: Sleep = 8
study: Study = 4
other: Other = 12
step "Baseline": A regular weekday.
step "Exam week": Study time doubles and sleep drops.
  set sleep = 6
  set study = 8
  set other = 10
  mark study: accent
  tag study: +4 h
```

- Rules: 2 to 12 slices, none negative, sum above zero.
- Neutral fills cycle through three ink-opacity levels so adjacent slices stay distinct; color comes only from `mark`.
- Labels and values sit outside the circle; small or crowded slices move vertically without overlapping and connect with a thin leader line.
- `plot pie` takes no extra arguments after the header.

## `plot`

2D Cartesian plots for lines, math curves, scatter points, right-continuous step CDFs, shaded areas, and dashed reference rules.

```flow
plot
x: z = -3..3
y: Density = 0..0.45
curve f: Normal = normal(x, 0, 1)
area p: 68% = f, -1..1
rule m: Mean = x 0
mark p: accent
```

- Axes: `x: Title = low..high` and `y: Title = low..high` (both optional, though curves need an x range either from `x:` or from point data). Units belong in the axis title.
- Series kinds: `line`, `points`, `stairs`, `curve`, `area`, `rule`. Every series accepts `focus`, `tag`, `mark`, `hide`, `show`, and `set` (`set f = expr` for curves, `set a = (x, y), ...` for point series).
- Expressions: numbers, `x`, `pi`, `e`, `+ - * / ^` (unary minus binds looser than `^`, so `-x^2` is `-(x^2)`), parentheses, and functions `exp`, `ln`, `log2`, `sqrt`, `abs`, `sin`, `cos`, `tan`, `floor`, `min`, `max`, `fact`, `normal(x, mean, sd)`. No implicit multiplication (`2*x`, not `2x`). Length limit 300, depth limit 32.
- `area p: 68% = f, -1..1` shades under `f` to `y = 0`; `area d: Diff = f, g, 0..2` shades between two series.
- `rule m: Mean = x 3` draws a dashed vertical line at `x = 3`; use `y 10` for a horizontal line.
- `stairs` is right-continuous with closed and open dots at jumps when there are 12 or fewer points.
- Limits: 8 series, 200 points per series, 200 samples per curve.

## `plot bars`

Bar charts anchored at zero, in plain mode (one bar per line) or grouped mode (using `axes`).

```flow
plot bars
unit ms
axes Read, Write
a: Disk = 8, 12
b: SSD = 1, 2
mark b: accent
```

- Plain mode: `Sleep = 8` gives one bar per line (up to 12 bars).
- Grouped mode: `axes Col1, Col2, ...` gives up to 12 categories with up to 6 series.
- The baseline is always zero; negative values extend downward (or left in horizontal mode).
- Long category names automatically switch to horizontal bars so all text stays level.

## `plot radar`

Compare 1 to 4 series across 3 to 10 radial axes within a fixed numeric range.

```flow
plot radar 0..5
axes Speed, Memory, Battery, Screen, Ports
a: Laptop A = 4, 3, 5, 3, 2
b: Laptop B = 3, 5, 2, 4, 4
mark a: accent
```

- Header requires a range (`low..high` with `low < high`). Values outside the range are errors.
- Draws up to 6 concentric rings with one ring per whole step where it fits.

## `plot quadrant`

A square divided across both middles, with labeled points placed by two `0..1` coordinates.

```flow
plot quadrant
x: Not urgent .. Urgent
y: Not important .. Important
exam: Exam tomorrow = 0.8, 0.85
start: Start the project = 0.22, 0.75
email: Most email = 0.75, 0.3
tidy: Tidy folders = 0.2, 0.2
mark exam: accent
```

- Optional end labels: `x: Low .. High` and `y: Low .. High`.
- Limits: 1 to 40 points, each with coordinates between `0` and `1`.

## Forms registry

Forms are registered in `FlowForms.all` (`Packages/FlotionKit/Sources/FlotionCore/Diagrams/Flow/FlowForms.swift`). New forms plug into `FlowSyntax`, `FlowItems`, and `FlowScene.Mark` without changing the player.
