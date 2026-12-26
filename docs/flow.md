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

## Forms registry

Forms are registered in `FlowForms.all` (`Packages/FlotionKit/Sources/FlotionCore/Diagrams/Flow/FlowForms.swift`). New forms plug into `FlowSyntax`, `FlowItems`, and `FlowScene.Mark` without changing the player.
