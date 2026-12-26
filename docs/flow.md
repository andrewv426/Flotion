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
- `mark`, `focus`, and `tag` may also appear before the first step, in every form. They describe the starting picture, or the only one when a figure has no steps.
- `focus` lasts for its own step. Everything else carries on until it is changed.
- Something declared inside a step appears at that step.
- Tones are `accent`, `good`, `warn`, `bad`, `muted`, and `none` (which clears a tone).
- Numbers are written bare. `20%` or `12 ms` is an error that says to write `20` and `unit %`.
- All text from the source is rendered through `textContent` in the player; SVG paths and coordinates are produced only by Flotion.

### Motion between steps

What stays moves first, then what is new arrives. A bar, slice, cell, or label that exists in both steps glides from its old place and size to its new one. New lines draw themselves from their start, and an arrowhead appears when its line reaches it. Other new marks fade in after the move. Something that leaves fades out where it is. Messages from `send` travel once the new step has settled.

Figures play their steps in full even when macOS Reduce Motion is on, because the movement carries the explanation.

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
- Marked arrows: `mark a -> b: good` colors an arrow with its head and label. `mark a -> b: ack: good` picks the one labeled `ack`. `focus a -> b` keeps that arrow and its two ends lit.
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
- `mark` and `focus` also take messages. `a -> b` means every message from `a` to `b` written before that line; `a -> b: label` means the ones with that label, as in `mark db -> api: rows: good`.
- Limits: 12 participants, 60 messages, 30 notes, 20 groups, 60 steps.
- `sequence` takes no extra arguments after the header and does not use `unit` or numbers.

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
- An area's label sits on the area when it fits. Otherwise it sits in clear space, with a leader that ends in a dot inside the area.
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
- Draws up to 6 concentric rings with one ring per whole step where it fits. Ring numbers sit in one straight line; a number a series would cross is left out, but never the outermost.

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

## `lanes`

Timelines over a shared axis: CPU schedules, pipelines, Gantt charts with dates, digital waveforms, and vertical reference markers.

```flow
lanes
unit ms
cpu: CPU
disk: Disk
on cpu: P1 = 0..4, P2 = 4..7, P1 = 7..9
on disk: Read = 5..7
P1 -> Read
signal clk: Clock = 0, 1, 0, 1, 0, 1, 0, 1, 0
at 5: Deadline
mark P1: accent
```

- Ranges are `a..b` with `a < b`, using decimals or ISO dates (`YYYY-MM-DD`). One figure uses numbers or dates, never both.
- A bar id names every bar with that id, so `mark P1: accent` colors all of them. `lane.id` names one bar: `mark cpu.P1: good`, `tag ready.P1: waiting`, `cpu.P1 -> disk.Read`. `set` needs `lane.id` when the id is on several lanes; an unknown name gets a guess.
- Overlapping bars in the same lane automatically stack onto extra rows.
- `a -> b` draws an end-to-start dependency arrow from a bar's end to another bar's start. When a name has multiple bars, Flotion picks the pair nearest in time: the smallest non-negative gap from end to start, or if none exists, the smallest absolute gap.
- An arrow leaves the end of its source bar and enters the start of its target. It runs straight, bends once, or runs along a track in the gap beside the target's row. A vertical may pass behind a bar; a horizontal never touches a bar other than its ends. Bars joined by an arrow and less than 30 pt apart go on separate rows. A bar takes at most three arrows out and three in.
- Grid lines and `at` lines run behind the bars.
- `signal id: Label = ...` aligns one value per numeric unit with the axis. `0` and `1` draw as a binary waveform; other values merge into labeled bus segments.
- `at <value>: Label` draws a vertical reference line with a label.
- Limits: 16 lanes, 80 bars, 12 signals (64 values each), 40 dependencies, 12 markers, 60 steps.

## `lanes git`

Commit history graphs with commits left to right in source order and one row per branch.

```flow
lanes git
on main: a, b
branch feature from b: c, d
on main: merge feature, e
mark feature: accent
mark merge-feature: good
```

- `on branch: a, b` appends commits to a branch (creating the branch row on first use).
- `branch name from id: c, d` forks a new branch from an existing commit id.
- `merge branch` creates a merge commit labeled `merge` with automatic id `merge-<branch>` (then `merge-<branch>-2`, `-3`, ... if merged again). Write `merge branch as m1` to give it an explicit id and label.
- `mark`, `focus`, `tag`, `hide`, `show`, and `set` accept commit ids (including merge ids), branch names, or both. Marking a branch colors its row, lines, and commits unless overridden on a commit.
- Steps can add branches and commits so history grows over time with fixed column and row positions.
- A fork drops from its parent straight down or up, turns, and runs along its own row to its first commit. Forks from one commit share that line. A merge runs along its source's row to the merge commit, then rises or drops into it. A merge that would pass another commit on its source row runs along a track between rows instead. Every commit keeps its own column, so a line never passes through another commit.
- Limits: 12 branches, 60 commits, 60 steps.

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
- Regions: `a`, `a & b`, `a | b`, `a only`, `a & b only`, `a & b & c`, `outside`, and `outside <expr>` for complement (`outside a | b` is the complement of `a | b`). Order does not matter: `b & a` is `a & b`. `∩` and `∪` work in place of `&` and `|`.
- In three sets, `a & b: text` means the entire intersection (both `a & b only` and `a & b & c`), so its contents are shown outside with its region name instead of inside one sub-region. Use `a & b only: text` for items in `a` and `b` but not `c`.
- `a only` is inside `a` and outside every other set, except sets that contain `a`. So with `a in b`, `a only` is `a` without the rest of `b`, and `z only` with `z in q` is Z without N.
- Relations: `a apart b` draws two separate circles and `a in b` draws `a` inside `b`. Contradictions such as contents in `a & b` of separate sets are rejected.
- Contents are plain text: numbers, words, or expressions such as `P(A) = 0.3`. A comma list breaks at its commas, one item per line when that fits.
- When contents do not fit, all circles grow together, up to 1.7 times and never past 708 pt for the figure. When any region needs smaller text, every region uses it, so contents share one size and weight.
- Contents that still do not fit inside an overlap go above or below the circles, centered on it. A tag that does not fit goes outside on its own thin leader line, and the value stays inside when it can.
- A leader ends in a dot inside its region and never runs through text. If a region has no clear leader, its contents move under the figure as a note that names the region, such as `Rational only: Q minus Z`.
- Contents keep 14 pt from a set name above or below them, and 24 pt beside one (10 pt when space is short).
- A composite region's note sits under the universe box and names its region with set names, such as `A & B: 0.20`. Names of sets above their circles share one line; a tag hangs under its name.
- Marks fill exact regions with no internal seams and no double shading. When two marks cover the same place, the later mark wins.
- `sets` supports `mark`, `focus`, `tag`, `set`, `hide`, `show`, and `step "Title": caption`. Reserved set ids: `only`, `outside`, `universe`, `apart`, `in`.

## Forms registry

Forms are registered in `FlowForms.all` (`Packages/FlotionKit/Sources/FlotionCore/Diagrams/Flow/FlowForms.swift`). New forms plug into `FlowSyntax`, `FlowItems`, and `FlowScene.Mark` without changing the player.

