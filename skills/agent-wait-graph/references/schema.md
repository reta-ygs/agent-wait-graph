# Schema Specification (`schema_version: "0.1"`)

This document defines the minimal interoperability contract for `agent-wait-graph`.
Local stores may use any internal structure, provided they can losslessly map to and from these JSON shapes when validating, visualizing, or exchanging data.

Machine-readable JSON Schemas live in `../../../schemas/`:
- `wait.schema.json`
- `event.schema.json`
- `bundle.schema.json`

## Common Conventions

- **Open World**: All objects allow additional properties or custom data inside `ext` / `payload`. Consumers MUST preserve unknown fields and unknown event types rather than failing.
- **Identifiers (`id`)**: MUST be globally unique across collaborators. Prefix with an owner/namespace (e.g., `alice/wait-01JQ9X...`, `team-a/evt-20261219-01`) or use a URI/URN.
- **References (`ref`, `subject`)**: SHOULD follow a lightweight `<scheme>:<locator>` URI convention (e.g., `pr:org/repo#101`, `release:org/repo@v1.1`, `approval:agent-a/db-plan`, `work:proj/task-42`) so independent users referring to the same artifact link automatically.
- **Timestamps**: RFC 3339 / ISO 8601 UTC strings (e.g., `2026-12-19T15:00:00Z`).
- **Visibility**: `"private"` (default) | `"shared"` | `"team"` | `"public"`, or a scoped string `"shared:<group>"`.

---

## 1. `Wait`

A waiting contract (subscription) describing what an agent, task, or human is waiting on.

### Required Fields

| Field | Type | Description |
| :--- | :--- | :--- |
| `id` | `string` | Globally unique or namespaced wait identifier. |
| `subject` | `string` | The blocked work item, agent task, or target resource (`<scheme>:<locator>` recommended). |
| `waiting_for` | `Condition` | Single event matcher, or boolean composite (`{ "all": [...] }` / `{ "any": [...] }`). |
| `state` | `enum` | Lifecycle of the wait itself (not the external task): `"waiting"` \| `"triggered"` \| `"resolved"` \| `"cancelled"`. |

### `Condition` Shape

- **Leaf matcher**:
  - `event` (`string`, required): User-defined event type (dot-delimited recommended, e.g., `pr.merged`, `approval.granted`, `release.published`).
  - `ref` (`string`, optional): Target reference matched against `Event.ref` (exact match, or trailing `*` prefix wildcard such as `release:org/repo@v1.1*`).
  - `actor` (`"human" | "agent" | "external"`, optional): Who controls the event currently blocking progress (useful for surfacing human approvals and external team dependencies).
  - `match` (`object`, optional): Subset key-value match evaluated against `Event.payload`.
  - `note` (`string`, optional): Human-readable reason for the dependency.
- **Composite matcher**:
  - `{ "all": [Condition, ...] }` — Satisfied when every child condition has been satisfied.
  - `{ "any": [Condition, ...] }` — Satisfied when at least one child condition has been satisfied.

### Optional Standard Fields

| Field | Type | Description |
| :--- | :--- | :--- |
| `title` | `string` | Short human-readable summary of the wait. |
| `owner` | `string` | Namespace/identity that owns and may mutate this `Wait` (Single-Writer principle). |
| `actor` | `"agent" \| "human" \| "external"` | Who acts once the wait triggers. |
| `recurring` | `boolean` | Default `false`. When `true`, remains active after firing and records each processed event ID in `triggered_by`. |
| `then` | `object` | Follow-up intent: `{ "mode": "notify" \| "propose" \| "auto", "instruction": "...", "target": "..." }`. Default `mode` is `"notify"`. |
| `then.target` | `string` | URI of the session that receives `then.instruction` (e.g., `session:api-worker`, `terminal:t5`). Separate from `subject`, because several sessions can share one subject. A consumer that cannot resolve it MUST surface the wait to the user, never guess. |
| `baseline` | `object` | What was already true at registration. Standard key `observed_at` (RFC 3339); other keys are free-form (`head_sha`, `review_id`, ...). Facts not newer than the baseline MUST NOT satisfy the wait. |
| `produces` | `array<EventSpec>` | Events expected when this `subject` advances (`[{ "event": "...", "ref": "..." }]`). Enables automatic multi-hop graph edges. |
| `visibility` | `string` | Default `"private"`. Controls export eligibility in shared bundles and hubs. |
| `triggered_by` | `array<string>` | Event IDs that satisfied this wait (prevents duplicate firing and provides audit trail). |
| `created_at` | `string` | RFC 3339 creation timestamp. |
| `updated_at` | `string` | RFC 3339 last update timestamp. |
| `ext` | `object` | Free-form extension metadata. Optional conventions: `question`, `options`, `target_instance`, `check` (`lifecycle.md`). |

See `lifecycle.md` for how `baseline`, `then.target`, and state transitions behave.

---

## 2. `Event`

An immutable fact envelope representing something observed, reported, or emitted.

### Required Fields

| Field | Type | Description |
| :--- | :--- | :--- |
| `id` | `string` | Globally unique or namespaced event identifier. |
| `type` | `string` | User-defined event type matching `Condition.event`. |
| `time` | `string` | RFC 3339 timestamp when the event occurred, or was first observed if the source does not say. Compared with `Wait.baseline.observed_at`. |

### Optional Standard Fields

| Field | Type | Description |
| :--- | :--- | :--- |
| `ref` | `string` | Target reference matched against `Condition.ref`. |
| `source` | `string` | Origin of the event (e.g., `alice/manual`, `alice/sensor`, `bob/agent`). |
| `subject` | `string` | Optional related subject URI. |
| `visibility` | `string` | Default `"private"`. |
| `payload` | `object` | Free-form JSON object carrying event-specific details. By convention, `outcome` holds the ending as a short word (e.g., `approved`, `failed`, `cancelled`), and `answer` the reply to a question. |

---

## 3. `Exchange Bundle`

The portable unit used to pass data between stores, teammates, visualization renderers, and future event hubs.

| Field | Type | Required | Description |
| :--- | :--- | :--- | :--- |
| `schema_version` | `"0.1"` | Yes | Protocol version string. |
| `owner` | `string` | Yes | Exporter namespace/identity. |
| `exported_at` | `string` | Yes | RFC 3339 export timestamp. |
| `waits` | `array<Wait>` | Yes | Wait records (excluding `"private"` when sharing externally). |
| `events` | `array<Event>` | Yes | Relevant or recent events (excluding `"private"` when sharing externally). |
| `ext` | `object` | No | Free-form metadata (e.g., scope, filters, notes). |

### Merging Multiple Bundles

When combining bundles from multiple owners into a unified view:
1. Union `waits` by `id` and `events` by `id`.
2. If the same `id` appears multiple times from the **same `owner`**, keep the record with the newer `updated_at` (or newer `exported_at`).
3. Never allow an import from `owner B` to overwrite a record belonging to `owner A` (Single-Writer protection).
4. Compute graph links across the combined set using the rules in `views.md`.
