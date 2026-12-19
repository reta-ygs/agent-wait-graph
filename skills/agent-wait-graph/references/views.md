# Visualization & View Semantics

`agent-wait-graph` does not prescribe a specific UI, chart engine, or terminal format.
Instead, it defines **how to derive the graph** and **four standard views** that any agent can project into the user's preferred renderer (structured UI components, diagram syntax, tables, text trees, or interactive canvases).

---

## 1. Graph Derivation Rules

Given a set of active `Wait` records (`state` in `["waiting", "triggered"]`, or `recurring: true`):

1. **Wait Nodes**: Each `Wait` becomes a node identified by `wait.id` (labeled by `title` or `subject`).
2. **Event-Based Linking (Primary)**:
   - For each leaf condition `C` in `Wait B.waiting_for`, find any `Wait A` whose `produces` contains an entry matching `C.event` and `C.ref` (respecting trailing `*` wildcard).
   - Add a directed edge **`Wait A` ──(`C.event`, `C.ref`)──▶ `Wait B`** ("A unblocks B").
3. **Subject Fallback Linking (Secondary)**:
   - If no `produces` matches `C`, check whether another `Wait A` has `A.subject == C.ref`.
   - If so, add a directed edge **`Wait A` ──(`C.event`)──▶ `Wait B`**.
4. **External / Root Blocker Nodes**:
   - If a leaf condition `C` does not match any `Wait` in the current dataset, synthesize a virtual upstream **Blocker Node** keyed by `(C.event, C.ref, C.actor)` and add an edge **`Blocker` ──▶ `Wait B`**.
   - This automatically represents human approvals, external team deliverables, and system releases without requiring dummy task records.
5. **Cycle Detection**:
   - Flag any directed cycle (`A -> ... -> A`) explicitly as a deadlock warning.

---

## 2. Four Standard Views

### View 1: Root Blockers & Approval Bottlenecks (Priority View)

Answers: *"Where is the project actually stuck right now, and which single approval or blocker will unblock the most work?"*

- **Root Blocker**: Any unresolved node (either a synthesized External/Human Blocker or an active `Wait` with `state == "waiting"` that has no unresolved upstream `Wait`).
- **Impact Score (`impact_count`)**: Number of distinct downstream active `Wait` nodes reachable from that root blocker.
- **Highlight**: Call out nodes where `waiting_for.actor == "human"` (or approval-related events) and show the full chain of stalled agents/tasks behind each one.
- **Sort order**: Descending `impact_count`, then oldest `created_at` first.

### View 2: Dependency Chain (Wait Graph)

Answers: *"How do tasks, agents, approvals, and releases depend on one another end-to-end?"*

- Show nodes grouped or badged by:
  - **Who is blocking** (`human` / `agent` / `external`)
  - **Wait state** (`waiting` / `triggered` / `recurring`)
  - **Owner** (especially helpful when merging multiple teammates' bundles)
- Label edges with the triggering `event` (and `ref` when helpful) so the exact release/merge/approval condition is visible.
- Distinguish `all` (AND gate) vs `any` (OR gate) when a wait has composite conditions.

### View 3: Actionable Queue (Triggered)

Answers: *"What events have already happened so we can move right now?"*

- List all `Wait` records with `state == "triggered"` (plus newly fired entries for `recurring` watches).
- Show: `title`/`subject`, triggering `Event` (`type`, `time`, `source`), `actor`, `then.mode` (`notify` / `propose` / `auto`), and `then.instruction`.

### View 4: Active Watches (Recurring Cycles)

Answers: *"What ongoing release or workflow cycles are being watched?"*

- List all `Wait` records with `recurring: true`.
- Show: watched `waiting_for` pattern, `produces` (downstream impact), count of `triggered_by` events, and timestamp of the latest matched event.

---

## 3. Projection Guidance for Any Renderer

When handing data to a user's chosen renderer, project the derived result into a clean intermediate summary containing:
- `summary`: counts of active waits, triggered items, root blockers, human approval bottlenecks, and detected cycles.
- `bottlenecks`: ordered list of root blockers with `impact_count` and affected downstream IDs.
- `graph`: `{ nodes: [...], edges: [...] }` ready for diagram or UI rendering.
- `actionable`: list of triggered waits with `then` instructions.
- `watches`: list of recurring watches.
