# Adapters & Extensibility Guide

`agent-wait-graph` keeps its core thin by treating **stores**, **event sensors**, **visualizers**, and **multi-agent hubs** as replaceable adapters around the Exchange Bundle contract.

---

## 1. Local Profile Convention

By default, treat the entire user environment (across all repositories, worktrees, and agent sessions) as **one unified wait graph** backed by a single user-level store—for example:
- Profile: `$XDG_CONFIG_HOME/agent-wait-graph/profile.yaml` (or `~/.config/agent-wait-graph/profile.yaml`)
- Default store: `$XDG_DATA_HOME/agent-wait-graph` (or `~/.local/share/agent-wait-graph`)

Only create a separate per-project store when explicitly requested. Because multiple projects coexist in one store, qualify `subject` and `ref` values with project/repo locators (e.g., `pr:org/repo#102`, `release:org/repo@v1.1`).

A local profile may state:
- `owner`: Local namespace for IDs and bundle exports.
- `store`: Where waits and events are persisted and in what format.
- `ref_conventions` / `event_conventions`: Local naming patterns for external systems.
- `visualization`: Preferred presentation style or rendering tool.
- `attention`: Local thresholds, such as the age at which a wait counts as stale.
- `hub`: Optional endpoint or shared exchange location for team collaboration.

See `../../../examples/profile.example.yaml` for a concrete template.

---

## 2. Custom Store Adapters

Any storage mechanism works as long as it supports two conceptual boundaries:
1. **Export**: Produce a valid `Exchange Bundle` JSON (`schemas/bundle.schema.json`).
2. **Apply / Record**: Persist new `Wait` records, new `Event` records, and minimal wait-state transitions (`waiting` -> `triggered` -> `resolved` | `cancelled`, plus `triggered_by`). Apply each transition atomically and only from the expected state, so that concurrent agents and retries are safe (`lifecycle.md`).

A failed read is an error, not an empty store: report it as `unknown` (`views.md`).

Common lightweight store patterns:
- **Human-editable files**: One Markdown file with frontmatter per `Wait`, plus an append-only `events.jsonl`.
- **Append-only logs**: `waits.jsonl` + `events.jsonl` (easy to diff, script, and snapshot).
- **Embedded database**: Local relational or document store for high volume.
- **Hybrid overlay**: Pull task metadata on demand from external trackers while storing only `Wait` overlays locally.

---

## 3. Event Sensors (External Observations -> `Event`)

Sensors translate changes in external systems into `Event` envelopes. They can operate in three modes:

1. **On-demand check**: When asked to sync or visualize, inspect external tools and emit events for newly observed facts.
2. **Scheduled / background watch**: A periodic job or local orchestrator checks external systems and appends matching `Event` records.
3. **Human / agent declaration**: A human or agent directly records an unstructured real-world confirmation (for example, a confirmation message in a chat channel) as a structured `Event`.

### Avoiding Missed Transitions (Level-to-Edge Synthesis)

If a sensor only watches live streams, offline periods can miss transitions.
Instead, when inspecting an external resource referenced by an active `Wait`, if the resource is **already in the target state**, synthesize the corresponding `Event` with an `id` derived from the source fact, so the wait reliably triggers once without firing repeatedly.

Check the wait's `baseline` first. A state that already held at registration is an old fact: a second review wait on the same pull request must not fire on the review that ended the first one. Set `Event.time` to when the fact occurred, not to when the check ran.

`lifecycle.md` covers failed checks, endings from before registration, and endings derived from a set, such as "CI passed".

### Candidate Sensor Patterns (Non-Normative)

- **External terminal / agent supervisor (e.g., `herdr-core`)**: Observe live agent sessions from outside using structured status snapshots and live event streams (e.g., `blocked` for human-approval waits, `done`/`error` for completion), correlate sessions with labels, and convert transitions into `Event` envelopes without scraping terminal text.
- **Clock**: Record `time.reached` for each `time:<RFC 3339 UTC>` ref that has passed. Run it first, independently of sensors that can fail.
- **Tracker / VCS / Chat checks**: Poll or subscribe to pull request, issue, release, or confirmation events and map them to user-defined `Event` types.

### Linking Sessions to Work Items (Optional)

A session sensor may also relate a session to the pull request, issue, or project it works on, so that views can group them. Describe each link as `{ "session": "session:api-worker", "ref": "pr:acme/app#401", "basis": "explicit" }`.

- **`explicit`**: declared by the user or the agent, such as a session label, or a `Wait` with that `then.target` and `subject`.
- **`inferred`**: a candidate derived from evidence such as a branch name, working directory, or a mention in text. Add `evidence` to say which.

Always display inferred links as inferred. Never route instructions by them, and never turn them into explicit links without confirmation. Keep explicit links where the session's own metadata lives; if there is no such place, use `Wait.ext.links`.

---

## 4. Visualization Renderers

Renderers consume only the derived views from `views.md` (or the Exchange Bundle directly).
Keep renderer-specific choices in the user's local profile or environment skills rather than hardcoding them in `SKILL.md`.

### Candidate Renderers (Non-Normative)

- **`json-render`**: Project bottlenecks, queues, and dependency summaries into structured interactive terminal or web UI components.
- **`Mermaid`**: Render the derived `{ nodes, edges }` dependency graph in Markdown, docs, or chat threads.
- **Tables / Trees / Canvas**: Lightweight plain-text summaries or any visual canvas preferred by the user.

---

## 5. Evolving to a Multi-Agent Event Hub

Because every local `Wait` is already an event subscription and every fact is an `Event` envelope, moving from local-only use to a shared team hub requires **no schema redesign**:

1. **Static Exchange (Zero Infrastructure)**:
   - Export non-private Exchange Bundles (e.g., to a shared repository, artifact store, or chat) and merge them to visualize cross-member blockers and approval chains.
2. **Relay Hub (Publish / Subscribe)**:
   - Keep the hub intentionally thin (**dumb relay, smart agents**): route `Event` envelopes and index non-private `Wait` subscriptions without becoming a heavy central task database.
   - Each member's agent subscribes its `visibility != "private"` waits to the hub and publishes shareable events.
   - When a matching event arrives from a teammate or external integration, the receiving agent records the `Event` locally, marks its local `Wait` as `triggered` if the event is newer than the `baseline`, and follows `then.mode` (`notify` / `propose` / `auto`).
3. **Privacy Boundary**:
   - Enforce an outbound filter before anything leaves the local machine: only emit entries whose `visibility` permits sharing, and strip local paths, secrets, private notes, and local-only session details (such as `ext.target_instance` and delivery records) from `ext`, `payload`, `baseline`, and `then` (`target` and `instruction`).
