# agent-wait-graph

A thin, tool-agnostic skill and interoperability specification for modeling and visualizing **what AI agents and humans are waiting on**—without building a heavy state-management database.

## Core Idea

External tools (issue trackers, Git hosts, chat tools, CI systems) are already the source of truth for task and PR states. Duplicating that state in another database creates drift and maintenance overhead.

`agent-wait-graph` tracks only two minimal primitives:

1. **`Wait`** — A subscription / waiting contract: *who* is waiting on *which event*, *what* to do once it fires and *which session* should do it, and (optionally) *what event* this work will produce when it advances.
2. **`Event`** — An immutable fact envelope (`type`, `time`, `ref`, `payload`) with user-defined event names and open payloads.

By matching `waiting_for` against `produces` (or `subject`), any agent or viewer can reconstruct:

- **Dependency chains** across multiple agent tasks and external blockers
- **Approval bottlenecks** — which waiting agent or human approval is stalling the most downstream work (root-blocker impact)
- **Actionable items** — waits whose trigger event has arrived
- **Forgotten work** — sessions that stopped without a registered wait, when a session sensor is available
- **Recurring watches** — ongoing cycle checks such as release draft-to-publish flows

## Design Principles

- **One environment-wide store by default**: Track all waits across repositories, worktrees, and agents in one shared location per environment (e.g., `~/.local/share/agent-wait-graph`) unless explicitly scoped to a single project.
- **No mandatory database or storage format**: Store waits and events in Markdown, YAML, JSONL, SQLite, or an existing system—whatever fits your workflow.
- **Open event taxonomy**: Define your own event types and URI-like `ref` schemes. Unknown fields and event types are preserved, not rejected.
- **Renderer-agnostic visualization**: The skill defines *what views to compute*, never hardcoding a specific UI, chart library, or orchestrator.
- **Interoperable by default**: Exchange snapshots across people, tools, or a future multi-agent event hub via a single JSON **Exchange Bundle** format (`schemas/bundle.schema.json`), with `visibility: "private"` by default.
- **Resumable waits**: Wait on every ending, ignore facts older than the wait's `baseline`, and write instructions a different agent can follow. A satisfied wait is a notification, not permission to act.
- **Single-writer ownership**: Every `Wait` has an `owner`. External work is referenced by `ref` and synced via events—never mutated remotely.

## Repository Layout

```text
agent-wait-graph/
├── skills/
│   └── agent-wait-graph/
│       ├── SKILL.md                  # Thin agent skill (tool-agnostic)
│       └── references/
│           ├── schema.md             # Wait, Event, and Exchange Bundle contract
│           ├── lifecycle.md          # Registering, matching, and resuming waits safely
│           ├── views.md              # Renderer-agnostic view & bottleneck semantics
│           └── adapters.md           # Connecting custom stores, sensors, renderers, and hubs
├── schemas/                          # JSON Schema (Draft 2020-12) for validation & exchange
│   ├── wait.schema.json
│   ├── event.schema.json
│   └── bundle.schema.json
└── examples/                         # Concrete examples (kept outside the skill itself)
    ├── profile.example.yaml          # Local user/project profile example
    ├── stores/                       # Sample store layouts (Markdown+YAML, JSONL, SurrealDB)
    └── scenarios/                    # End-to-end bundle examples
```

## Quick Start

1. Install or symlink `skills/agent-wait-graph/` into your agent's skill directory.
2. Optionally create a local profile (see [`examples/profile.example.yaml`](examples/profile.example.yaml)) describing your preferred store path/format, event naming conventions, and visualization preference.
3. Ask your agent to register waits, record events, and render your wait graph using whatever visualization tool you prefer.
4. When collaborating with teammates (or plugging into a shared event hub later), export only non-private entries as an Exchange Bundle validated against [`schemas/bundle.schema.json`](schemas/bundle.schema.json).

## Optional Ecosystem Candidates

None of the tools below are required by the specification—they are illustrative candidates you can plug in as local adapters:

- **Agent Status Sensors & Event Triggers**:
  - **herdr-core (`hc`)** — Observe live agent terminals from the outside (`hc ls --json`, `hc events --json`) including structured `blocked` (human approval needed) / `done` / `error` states, correlate terminals via `hc label`, and notify waiting agents via `hc send`.
  - **External CLI / Webhook / Manual Sensors** — Any script, issue/PR/chat check, or explicit user report that emits `Event` envelopes.
- **Visualization Renderers**:
  - **json-render** — Render the derived bottlenecks, queues, and dependency graph as structured interactive terminal or web UI components.
  - **Mermaid** — Render dependency chains (`flowchart` / `graph`) directly in Markdown, docs, PR comments, or terminal viewers.
  - **Plain Text / Custom UI** — Trees, tables, HTML, or canvas formats.
- **Local Stores**:
  - SurrealDB local file (`surrealkv://`, schemaless + concurrent multi-agent access — see [`examples/stores/surrealdb/`](examples/stores/surrealdb/)), Markdown with YAML frontmatter, JSONL logs, SQLite, or custom overlays over existing trackers.

## License

MIT
