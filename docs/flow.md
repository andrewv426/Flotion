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

## `sets`

Venn and Euler diagrams of two or three sets for probability, logic, and membership. Circle placement is fixed and symmetric; areas are not drawn to scale.

```flow
sets
universe: Ω
a: Even
b: Prime
a & b: 2
a only: 4, 6, 8
b only: 3, 5, 7
outside: 1, 9
mark a & b: accent
```

- Declare 2 or 3 sets with `a: Name`. Use `universe: Ω` to draw and name the surrounding box; using `outside` implies the box.
- Regions: `a`, `a & b`, `a | b`, `a only`, `a & b only`, `a & b & c`, `outside`, and `outside <expr>` for complement (`outside a | b` is the complement of `a | b`). Order does not matter: `b & a` is `a & b`.
- In three sets, `a & b: text` means the entire intersection (both `a & b only` and `a & b & c`), so its contents are shown outside with its region name instead of inside one sub-region. Use `a & b only: text` for items in `a` and `b` but not `c`.
- Relations: `a apart b` draws two separate circles and `a in b` draws `a` inside `b`. Contradictions such as contents in `a & b` of separate sets are rejected.
- Contents are plain text (numbers, words, or expressions such as `P(A) = 0.3`). Contents that do not fit inside a region wrap. A tag that does not fit goes outside on its own thin leader line, and the value stays inside when it fits. If neither fits, the whole block goes outside. A leader ends inside its region at the point that crosses the fewest circle edges, and it never runs through text or along a point where two circles meet.
- Marks fill exact regions with no internal seams and no double shading. When two marks cover the same place, the later mark wins.
- `sets` supports `mark`, `focus`, `tag`, `set`, `hide`, `show`, and `step "Title": caption`. Reserved set ids: `only`, `outside`, `universe`, `apart`, `in`.

## Forms registry

Forms are registered in `FlowForms.all` (`Packages/FlotionKit/Sources/FlotionCore/Diagrams/Flow/FlowForms.swift`). New forms plug into `FlowSyntax`, `FlowItems`, and `FlowScene.Mark` without changing the player.
