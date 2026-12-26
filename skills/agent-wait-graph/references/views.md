# Visualization & View Semantics

`agent-wait-graph` does not prescribe a specific UI, chart engine, or terminal format.
Instead, it defines **how to derive the graph** and **four standard views** that any agent can project into the user's preferred renderer (structured UI components, diagram syntax, tables, text trees, or interactive canvases).

---

## 1. Graph Derivation Rules

Given a set of active `Wait` records (`state` in `["waiting", "triggered"]`; a resolved or cancelled recurring watch is not active):

1. **Wait Nodes**: Each `Wait` becomes a node identified by `wait.id` (labeled by `title` or `subject`).
   - Only a wait in state `waiting` is blocked, so in rules 2 to 4 only such a `Wait B` gets incoming edges. A `triggered` wait can still be the source of an edge: finishing it is what unblocks the others.
   - Under `all`, a branch that recorded events newer than the baseline already satisfy is done (that approval has been given): rules 2 to 4 draw no edge for its leaves.
   - Draw edges into a recurring watch differently (for example dashed), because no work is stopped behind it.
2. **Event-Based Linking (Primary)**:
   - A wait never links to itself: here and in rule 3, `A.id != B.id`. A wait may produce an event it also waits for, such as the merge of its own PR.
   - For each leaf condition `C` in `Wait B.waiting_for`, find any other `Wait A` whose `produces` contains an entry matching `C.event` and `C.ref` (respecting trailing `*` wildcard).
   - Add a directed edge **`Wait A` ──(`C.event`, `C.ref`)──▶ `Wait B`** ("A unblocks B").
3. **Subject Fallback Linking (Secondary)**:
   - If no `produces` matches `C`, check whether another `Wait A` has `A.subject == C.ref`.
   - If so, add a directed edge **`Wait A` ──(`C.event`)──▶ `Wait B`**.
4. **External / Root Blocker Nodes**:
   - If a leaf condition `C` does not match any **other** `Wait` in the current dataset, synthesize a virtual upstream **Blocker Node** keyed by `(C.event, C.ref, C.actor)` and add an edge **`Blocker` ──▶ `Wait B`** labeled with the event.
   - Alternative endings of one resource (approved / changes requested / merged / closed) are one blocker, not several: merge leaves that are direct children of the same `any` and share `ref` and `actor`, and key the node by `(ref, actor, set of events)`. Never merge leaves under `all`: two required approvals are two blockers.
   - A `time.reached` leaf beside other endings in the same `any` is their deadline: show it with their blocker, not as a root blocker of its own.
   - If any ending within the same `any` is linked to another `Wait`, do not synthesize a blocker for unlinked endings that share both its `ref` and its `actor`. Endings with another `actor` keep their blocker.
   - This automatically represents human approvals, external team deliverables, and system releases without requiring dummy task records.
5. **Cycle Detection**:
   - Flag any directed cycle (`A -> ... -> A`) explicitly as a deadlock warning.

Compute edges on every read. Never store them.

---

## 2. Four Standard Views

### View 1: Root Blockers & Approval Bottlenecks (Priority View)

Answers: *"Where is the project actually stuck right now, and which single approval or blocker will unblock the most work?"*

- **Root Blocker**: Any node with outgoing edges and no unresolved upstream node: a synthesized External/Human Blocker, or a `triggered` wait that holds up others. Show the latter as work to finish, not as an external blocker.
- **Impact Score (`impact_count`)**: Number of distinct downstream `Wait` nodes reachable from that root blocker, not counting recurring watches or following edges into them.
- **Highlight**: Call out nodes where `waiting_for.actor == "human"` (or approval-related events) and show the full chain of stalled agents/tasks behind each one.
- **Sort order**: Items the user can act on first, then descending `impact_count`, then oldest `created_at` first.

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
- Show: `title`/`subject`, triggering `Event` (`type`, `time`, `source`), `actor`, `then.mode` (`notify` / `propose` / `auto`), `then.target`, `payload.outcome`, and `then.instruction`.
- Flag entries whose `then.target` is missing, unresolvable, ambiguous, or now a different session: the user has to pick the recipient.
- Show whether the instruction was sent, not sent, or has an unknown result, if deliveries are recorded.

### View 4: Active Watches (Recurring Cycles)

Answers: *"What ongoing release or workflow cycles are being watched?"*

- List all active `Wait` records with `recurring: true`.
- Show: watched `waiting_for` pattern, `produces` (downstream impact), count of `triggered_by` events, and timestamp of the latest matched event.

---

## 3. Attention Items

Show these alongside the standard views when the data for them exists.

- **Stopped without a registered wait** (needs a session sensor): sessions that are idle, blocked, finished, or failed, and that have neither an active `Wait` naming them in `then.target` nor a running child session. This is the safety net for agents that forgot to register. A wait that shares only the `subject` does not explain the stop; show it as a possible match.
- **Stale waits**: `waiting` records with no change for longer than a locally chosen age. Ask for a check; do not cancel them automatically. Recurring watches are normally exempt, and so is a wait for a time that is still ahead.
- **Overdue waits**: still `waiting` well after their point in time, with no `time.reached` recorded. The checker is probably not running.
- **Ended before registration**: waits whose resource had already reached an ending that cannot repeat. Show the outcome; the owner acts on it and cancels the wait.
- **Deliveries with an unknown result**: the user checks whether the target received the instruction (`lifecycle.md`).
- **Undecidable waits**: records whose condition cannot be evaluated, such as a `baseline` without a usable key or an unreadable time.
- **Unknown sources**: if a store or sensor cannot be reached, show its data as `unknown`, with the time of the last successful read if known. An empty list means "checked, nothing there". While the wait store is unknown, do not report sessions as stopped without a wait.

Order everything that needs attention the same way: what only the user can resolve first, then by impact, then oldest first.

---

## 4. Projection Guidance for Any Renderer

When handing data to a user's chosen renderer, project the derived result into a clean intermediate summary containing:
- `summary`: counts of active waits, triggered items, root blockers, human approval bottlenecks, and detected cycles. Use `null`, not `0`, for counts from an unknown source.
- `bottlenecks`: ordered list of root blockers with `impact_count` and affected downstream IDs.
- `graph`: `{ nodes: [...], edges: [...] }` ready for diagram or UI rendering.
- `actionable`: list of triggered waits with `then` instructions.
- `watches`: list of recurring watches.
- `attention`: the attention items above, by kind.
- `sources`: each store and sensor with `ok` or `unknown`, so a renderer can tell missing data from no data.
