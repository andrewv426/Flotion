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

- Shapes: `box` (default), `pill`, `circle`, `diamond`, `database`, `start` (filled dot), `end` (ringed dot). Labels on `start` and `end` are optional and sit outside the dot.
- Tables: `table id "Title" { ... }` with rows split at the first `:` outside quotes, parentheses, and braces (max 24 rows). `mark table.row: accent` highlights a row.
- Self arrows: `a -> a: retry` draws a loop beside the node (up to 3 per node with distinct labels).
- Parallel arrows: two or more same-direction arrows between the same nodes are allowed when their labels differ. `send a -> b: label`, `show a -> b: label`, and `hide a -> b: label` pick the matching edge.
- Edge attributes: `{type: forward|backward|bidirectional|undirected, style: solid|dashed, from: 1, to: many}`.
- Chains and fan-out: `a -> b -> c` and `a -> b, c, d: label`.
- Groups: `group id "Title" { ... }`. Tables may sit inside a group.
- Limits: 80 nodes, 200 edges, 60 steps, 3 self arrows per node, 24 rows per table.

```flow
flow right
init {shape: start}
ready: Ready
running: Running
done {shape: end}
init -> ready
ready -> running: dispatch
running -> running: tick
running -> ready: preempt
running -> done: exit
step "Run": The process runs and ticks.
  send running -> running: tick
  mark running: accent
```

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

## `sequence`

Messages between participants over time. Left to right is who; top to bottom is when.

```flow
sequence
user: Browser {shape: pill}
api: API
db: Database {shape: database}
user -> api: GET /notes
api -> api: Check the token
group retry "Until it succeeds" {
  api -> db: SELECT
}
db -> api: rows {style: dashed}
note api: Cached for 60 s
```

Messages declared inside a step appear and travel in that step; `send a -> b: label` means the same. Groups can also open inside a step.

```flow
sequence
client: Client {shape: pill}
api: API
db: Postgres {shape: database}
step "Request": The client sends a request.
  client -> api: POST /notes
step "Retry": If the first query fails, the API tries again.
  group retry "Until it succeeds" {
    api -> db: INSERT
  }
step "Reply": The API confirms and caches the result.
  db -> api: ok {style: dashed}
  send api -> client: 201 Created {style: dashed}
  note api: Cached for 60 s
  mark client: good
```

- Participant shapes: `box` (default), `pill`, `circle`, `diamond`, `database`.
- Message attributes: `{style: solid|dashed, type: forward|backward|bidirectional|undirected}`.
- `focus`, `tag`, `mark`, `set`, `hide`, and `show` act on participants; focusing participants keeps the messages between them.
- Limits: 12 participants, 60 messages, 30 notes, 20 groups, 60 steps.
- `sequence` takes no extra arguments after the header and does not use `unit` or numbers.

## `cells`

Ordered strips of cells for arrays, page tables, memory layouts, stacks, packet headers, and matrices.

```flow
cells
row mem "Memory": 4, 8, _, 15
index mem = 0
row header "Packet": Version = 4, IHL = 4, Length = 16
column stack "Stack": main, f, g
pointer head "head" at mem[1]
mem[0] -> mem[3]: next
step "Advance": The head moves on.
  move head to mem[2]
  set mem[2]: 9
```

- Strip declarations: `row id "Title": a, b, c` and `column id "Title": a, b, c`. Omit the title to use the id, or write `""` to hide it.
- `_` draws an empty cell. Values in a strip without `=` are plain text (`4` is text `"4"`).
- Add `= size` on every cell in a strip (for example `Version = 4, IHL = 4, Length = 16`) to make cell widths proportional. `_ = 4` creates an empty sized cell. Optional `unit` prints after size values.
- Addresses: `index mem = 0` or `index mem = 0x1000 by 4`. Starting in hex prints hex labels. Indices sit under rows and left of columns.
- Pointers: `pointer id "Label" at mem[1]`. Two or more pointers on one cell stack without overlap. `move id to mem[2]` slides the pointer in a step. Pointers work in `mark`, `focus`, `hide`, and `show`.
- Arrows: `mem[0] -> mem[3]: next` connects single cells within one strip or across strips, routing around cell text. Arrows may be declared inside a step.
- Targets: `mem[2]`, `mem[1..3]`, or `mem` (the whole strip) work in `focus`, `tag`, `mark`, `hide`, and `show`. A single cell works in `set` (`set mem[2]: 9` or `set mem[2]: _`).
- Neighboring cells share one border line; marked cells draw their full border above neighbors.
- Consecutive rows with equal counts and no `=` align as a matrix.
- Limits: 24 strips, 64 cells per strip, 256 cells total, 16 pointers, 40 arrows.

## `cells treemap`

Squarified treemap where rectangle area is proportional to value, optionally organized into one level of groups.

```flow
cells treemap
unit GB
group media "Media" {
  Photos = 120
  Video = 80
}
Apps = 60
Docs = 25
Other = 15
mark media: accent
```

- Items are sorted biggest first with stable order and topology across steps so `set x = 9` resizes smoothly without jumping.
- Marking a group colors its entire block including the title bar.
- Values print with the optional `unit` under the name. Items too small for their label or value move to a compact list below so no information is lost.
- A block too small for a name shows its number, the item's place in the source (1 is the first item), and the list entry starts with the same number. A block too small for its number shows it just to its right.
- Limits: 1 to 40 items, none negative, sum above zero. No nested groups.

## Forms registry

Forms are registered in `FlowForms.all` (`Packages/FlotionKit/Sources/FlotionCore/Diagrams/Flow/FlowForms.swift`). New forms plug into `FlowSyntax`, `FlowItems`, and `FlowScene.Mark` without changing the player.
