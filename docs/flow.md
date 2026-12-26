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

## `flow mind`

A mind map where distance from the center shows detail. The first node named is the root, drawn as a pill in the center. Main branches split between right and left, balanced by leaf count, in source order (right side top to bottom, then left).

```flow
flow mind
Memory -> Paging, Segments
Memory -> Allocation, Eviction
Paging -> TLB, Faults
Segments -> Base, Limit
Allocation -> Buddy, Lists
Eviction -> LRU, Clock
TLB: Translation buffer
mark Paging: accent
```

- Arrows declare nodes on first use, using the id as the label. Chains (`a -> b -> c`) and fan-out (`a -> b, c`) both work.
- `id: Longer label` may come before or after the first arrow using `id`; declaring a label twice is an error. Quoted names at arrow ends are not supported.
- Root and main branches draw at 14 pt; deeper levels draw at 12 pt muted. Long labels wrap up to 3 lines near 22 characters.
- `mark id: tone` colors the node's text, the line into it, and its whole subtree; a mark on a deeper node overrides it there.
- Errors: a second parent, a cycle, a second root, and unknown names in verbs. `send` and `unit` are not supported here.
- Limits: 80 nodes, 8 levels.

## `flow sankey`

A Sankey diagram where band thickness equals value on one fixed scale across every step. Columns follow the longest path from sources, with sinks aligned on the right.

```flow
flow sankey
unit MW
Coal -> Plant = 60
Gas -> Plant = 40
Plant -> Power = 38
Plant -> Heat = 62
mark Power: accent
```

- Every arrow needs `= <number>` (zero or more). Arrows declare nodes on first use; `id: Longer label` may come before or after.
- In a chain or fan-out, the number applies to each arrow: `a -> b, c = 5` means 5 each.
- `mark id: tone` colors the node and the bands into it (or out of it if it has none in). `mark a -> b: tone` colors one band. `focus`, `hide`, and `show` also accept bands. `set a -> b = 50` changes a band smoothly across steps.
- An inner node whose incoming and outgoing totals differ is allowed; the difference shows as bar without a band.
- Errors: cycles, self arrows, missing or negative numbers, and duplicate `a -> b` arrows (add them up into one arrow).
- Limits: 40 nodes, 100 arrows.

## Forms registry

Forms are registered in `FlowForms.all` (`Packages/FlotionKit/Sources/FlotionCore/Diagrams/Flow/FlowForms.swift`). New forms plug into `FlowSyntax`, `FlowItems`, and `FlowScene.Mark` without changing the player.
