# Architecture

One rule shapes the layout: **all data logic lives in `FlotionCore`, and everything else goes through it.** The app, the MCP server and the in-app assistant are three clients of the same code, so anything the UI can do to a page an LLM can do through the same path.

The Assistant routes requests to the model selected in Flotion. Claude Code, Codex CLI, and Antigravity CLI all use the same bundled `flotion-mcp` server for chat. Inline edits use a tool-free request and the user applies the result.

```mermaid
flowchart TB
    subgraph app["Flotion.app — SwiftUI + AppKit"]
        sidebar["Sidebar<br/>page tree, Trash"]
        editor["Editor<br/>NSTableView, one NSTextView per block"]
        diagram["Diagram blocks<br/>sandboxed WKWebView, no network"]
        panel["Assistant panel<br/>and Edit with assistant"]
    end

    cli["claude CLI<br/>the user's own install,<br/>signed in with their subscription"]
    anthropic(["Anthropic"])
    codex["Codex CLI<br/>ChatGPT account"]
    agy["Antigravity CLI<br/>Google account"]
    external["External MCP clients<br/>Claude Code, Claude Desktop, others"]
    mcp["flotion-mcp<br/>Swift CLI inside the .app<br/>pages · blocks · search · diagrams"]

    subgraph kit["FlotionKit package"]
        editorlib["FlotionEditor<br/>view-free editing rules"]
        ai["FlotionAI<br/>provider, stream parser, chat session"]
        core["FlotionCore<br/>models · stores · Markdown · search<br/>change log · diagram validation"]
    end

    db[("flotion.sqlite<br/>WAL mode")]

    editor --> editorlib
    panel --> ai
    ai -- "spawns · stream-json over pipes" --> cli
    ai -- "text over stdin · JSON lines out" --> codex
    ai -- "ACP JSON-RPC" --> agy
    cli -- HTTPS --> anthropic
    cli -- "MCP over stdio" --> mcp
    codex -- "MCP over stdio" --> mcp
    agy -- "MCP over stdio" --> mcp
    external -- "MCP over stdio" --> mcp
    sidebar --> core
    editorlib --> core
    diagram --> core
    mcp --> core
    core --> db
    mcp -. "Darwin notification:<br/>workspace changed" .-> app
```

## Processes

| Process | Started by | Talks to |
|---|---|---|
| `Flotion.app` | the user | the database, through `FlotionCore` |
| `flotion-mcp` | an external client or any of the three in-app CLIs | the same database file; pings the app after each write |
| `claude` | the app, one per request | Anthropic over HTTPS; `flotion-mcp` over stdio |
| `codex` | the app, one per ChatGPT request | OpenAI through the user's ChatGPT sign-in and `flotion-mcp` over stdio |
| `agy acp` | the app, one per Antigravity request | Cached Antigravity sign-in and Flotion MCP servers supplied through ACP |

The app and `flotion-mcp` share one SQLite file in WAL mode. After a write, `flotion-mcp` posts a Darwin notification and the app reloads the changed page, merging block by block so text the user is typing is never overwritten.

## Targets

| Target | Depends on | Holds |
|---|---|---|
| `FlotionCore` | GRDB, swift-markdown | Schema and migrations, page and block stores, full-text search, Markdown codec, change log and undo, diagram validation and HTML template |
| `FlotionMCP` | Core, MCP Swift SDK | The 12 tools, their schemas, and a blocking stdio transport |
| `flotion-mcp` | FlotionMCP | The executable: three lines |
| `FlotionEditor` | Core | `EditorState`: split, merge, indent, reorder, Markdown shortcuts, undo, merging remote changes |
| `FlotionAI` | Core | Provider adapters, response parsing, chat session and prompts |
| `App/` | Core, Editor, AI | Views only |

## Data model

| Table | Purpose |
|---|---|
| `pages` | Tree of pages; `archived_at` is the Trash |
| `blocks` | Flat ordered list per page with a `depth` column. Plain text lives in `plain`; `text` holds JSON runs only when a block has formatting |
| `diagrams` | Diagram source: Flow text, or for the older formats a full HTML document or a JSON array of steps |
| `change_log` | Every write made by an AI or MCP client, with before and after, grouped into turns so a turn can be undone |
| `blocks_fts`, `pages_fts` | FTS5 indexes kept in sync by triggers |

## How the assistant is contained

Claude Code handles its own sign-in. Flotion runs the unmodified `claude` binary with:

- `--tools ""`: no built-in tools, so no shell and no file access
- `--strict-mcp-config` with one server, `flotion-mcp`
- `--setting-sources ""` and `--disable-slash-commands`: none of the user's coding setup
- `--permission-mode dontAsk` with only `mcp__flotion` allowed
- an empty working directory, and an environment with no API keys

`FlotionAITests` asserts the Claude flags and the Codex and Antigravity settings. Codex runs in a read-only sandbox with command execution, hooks, apps, plugins, and web search disabled. A chat request adds one stdio MCP server and enables calls to it. Antigravity runs through its Agent Client Protocol with default customizations disabled. A chat session receives the bundled Flotion MCP server with its database and turn actor. Inline sessions receive an empty server list. Flotion declines filesystem and terminal proxy requests, and grants MCP permissions only for Flotion tools. Flotion passes the workspace database and a unique turn actor to the bundled server. Every inline edit omits the MCP connection. The CLIs manage their own sign-ins.

## Context and storage

Settings refreshes the signed-in model catalogs through Codex app-server's `model/list` and Antigravity ACP's `session/new` model metadata. These metadata requests use the same account profiles as chat and stop after 15 seconds. Codex pagination and hidden entries are handled before publishing the list. New entries appear in the Assistant picker automatically, and model visibility choices persist in preferences. Catalogs refresh on return to Settings after sign-in and through **Check again**.

Flotion keeps the visible transcript in `ChatSession` in memory, for the life of the open chat. On a model switch it clears the native session ID and remembered page. The next send includes up to 12 recent completed exchanges within roughly 16 KB of text, plus the current page and selection. This replay carries prior user messages and assistant replies (including an annotation for an undone edit). Earlier page snapshots, tool arguments and results, and failed and stopped turns stay out of the replay. A long current page is fetched with `get_page` if needed.

Codex and Antigravity start a new CLI request and receive that replay on every turn. Claude can reuse its own session for consecutive turns with the same model. **New Chat** clears Flotion's conversation. Claude Code and Antigravity CLI may retain their own local sessions under their respective CLI profiles. Flotion runs Codex with `--ephemeral`, which disables its session rollout files.

The workspace's SQLite `change_log` persists before and after values of edits for Undo. It stores changes to notes and their turn attribution. Flotion keeps the chat transcript and tool responses out of that table.

## How a diagram is drawn

A diagram is written in Flow, a line-per-statement language with no coordinates, colours or sizes. See [docs/flow.md](flow.md) for the language reference. Ordinary `flow` graphs declare nodes, arrows, groups, and steps; registered forms (such as `plot pie`) sit behind `FlowForms.all`, reuse `FlowSyntax` and `FlowItems`, and emit `FlowScene.marks` that the same player renders. Everything between the source and the picture runs in `FlotionCore`, so the MCP server can reject a bad diagram at the tool call and the app knows a diagram's height before any web view exists.

```mermaid
flowchart LR
    source["Flow source<br/>(stored in diagrams)"] --> parser["FlowParser<br/>model, or problems by line"]
    parser --> states["states()<br/>the picture at each step"]
    parser --> layout["FlowLayout<br/>positions, arrow routes"]
    states --> scene["FlowScene<br/>resolved JSON"]
    layout --> scene
    scene --> player["Player in the web view<br/>switches between states"]
```

| Stage | What it decides |
|---|---|
| `FlowParser` | What the source means. Every problem is reported with its line and, where it can guess, the fix |
| `FlowDiagram.states()` | What is visible, labelled, coloured and dimmed at each step, and which nodes the step is about (they draw in ink, the rest at rest). `tag`, `mark`, `set`, `hide` and `show` carry forward; `send` and `focus` last one step |
| `FlowLayout` | Where things go, once, over everything the diagram ever shows, so nothing moves between steps. Layered: rank by longest path, order to avoid crossings, then align so chains are straight. Ports and tracks come before the spacing along the flow: each arrow runs level and plumb, turning on a track in the gap between two ranks, and each gap widens to hold its tracks and labels. Labels sit beside the longest free straight run |
| `FlowScene` | The SVG paths (straight runs with 8pt rounded corners) and per-step states, as JSON. Also the figure's height at a given width: the drawing, the step line and room for the longest caption, measured with CoreText |
| The player (`DiagramTemplate`, `Diagrams/Player/`) | Nothing. It draws the scene and moves between states with CSS transitions. Under the drawing it sets the step line (a station per step, titled, or numbered when the titles do not fit) and the caption with the step controls. The app draws "Fig. N" and the title above it |

## How diagrams are contained

A Flow diagram is data, not code: its labels reach the page only as text, and the script that draws it is Flotion's own. The older `html` format (still available as an escape hatch) and `steps` format (still rendered, no longer created) carry LLM-authored markup, so every diagram document is treated as untrusted:

1. `DiagramValidator` rejects Flow source with mistakes, and external references in HTML, before anything is stored, which also gives the model a useful error.
2. `DiagramTemplate` adds a Content-Security-Policy of `default-src 'none'` to every document.
3. The web view has a content rule that blocks every network request, a non-persistent data store, and refuses navigation.

The in-app self-test checks that `fetch()` and a remote image both fail inside a diagram.
