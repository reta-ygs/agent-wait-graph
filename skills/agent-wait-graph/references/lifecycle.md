# Wait Lifecycle: Register, Match, Resume

How to keep a wait from hanging forever, firing on old news, or waking the wrong agent.
Everything here uses the optional fields in `schema.md`; a store without them still works.

---

## 1. Register

Inspect the resource **before** registering. If an ending has already been reached, act on it now instead of waiting.

### Wait on every ending

A wait that names only success hangs when the work fails. List every way the wait can end with `any`:

| Waiting on | Endings |
| :--- | :--- |
| Pull request | `pr.approved`, `pr.changes_requested`, `pr.merged`, `pr.closed` (closed without merging) |
| CI run | `ci.passed`, `ci.failed`, `ci.cancelled` |
| Release | `release.published`, `release.failed`, `release.cancelled` |
| Approval | `approval.granted`, `approval.denied` |

The names are conventions, not a fixed list. Put the ending in `Event.payload.outcome` as a short word (`approved`, `failed`, ...) so the resuming agent can branch without parsing event types.

### Record a baseline

`baseline` states what was already true at registration.

- `observed_at` is when you **started** inspecting the resource, not when you saved the wait. Anything that happens in between is then still newer.
- Other keys (`head_sha`, `review_id`, ...) are hints for the sensor that understands them. Other consumers preserve them and do not interpret them.
- `baseline` says which facts are too old; `match` says which facts are relevant. To wait for CI on one commit, also set `match: { "head_sha": "..." }`, because a run for an older commit can finish later.

Without a `baseline`, any matching fact satisfies the wait, however old. That suits facts that happen once (a merge) but not repeatable ones (a review, a CI run, a recurring watch).

### Name the resume target

`subject` is what is blocked; `then.target` is who gets the instruction. Several sessions can share one subject, so never derive the target from it.

- Prefer a stable role name (`session:api-worker`) over an address that disappears with a restart (`terminal:t5`).
- If the target is missing or cannot be resolved, show the wait to the user. Never guess.
- Deliver only for waits you own. A target in an imported bundle names a session in someone else's environment.

### Write a self-contained instruction

Assume a different agent, with no memory of this conversation, reads `then.instruction` days later. Include:

- what was being done and where (repository, branch, PR);
- the next step for **each** ending;
- decisions already made, or a link to the notes that hold them;
- what must still be confirmed with the user.

"Continue" is not an instruction.

---

## 2. Match

### What counts as newer

An event can satisfy a wait only if `Event.time` is strictly later than `baseline.observed_at`.

- Set `Event.time` to when the fact **occurred**, as reported by the source. Stamping an old fact with the time of the check makes it look new.
- If the source exposes no occurrence time, use the time of the first observation. When registering a wait on such a source, record what is already true as an event no later than `observed_at`.
- If times are equal (coarse clocks) or `observed_at` is absent, only a sensor that understands another baseline key can decide, for example because the `review_id` differs. Otherwise leave the wait open and surface it.

With `all` or `any`, the baseline applies to every leaf.

### Level-to-edge synthesis

When a check finds the target state already reached, synthesize the event so that no transition is lost, but apply the baseline first: a state that already held at registration is not a new edge.

### Deterministic event IDs

Derive the ID from the source's own identifier, so that every check and every observer in one store produces the same ID for the same fact:

- `alice/evt-pr-acme-app-401-review-5001`
- `alice/evt-ci-run-9001-attempt-2`

Without a source identifier, hash `type`, `ref`, and the occurrence time. Never use a random value or the time of the check.

An ID that already exists is a reason to skip the insert, **not** the matching: the previous attempt may have stopped between the two.

---

## 3. Transition

| Operation | Allowed from | To | When repeated |
| :--- | :--- | :--- | :--- |
| Register | (none) | `waiting` | Returns the existing wait |
| Match | `waiting` | `triggered` | No change |
| Finish follow-up | `triggered` | `resolved` | No change |
| Cancel | `waiting`, `triggered` | `cancelled` | No change |

`resolved` and `cancelled` are final, including for recurring watches.

- **Make each change conditional** on the current state, in one atomic step (a conditional update, or a lock around read and write for plain files). Never read, decide, and then write unconditionally.
- **Name the operation; never "advance one step".** Reporting the same completion twice must leave the wait `triggered`. Only an explicit finish, made after the follow-up work is done, resolves it.
- **Concurrent completion**: the first ending wins. The other writer sees no change and must report the recorded outcome, not its own.
- **Several endings in one check**: a one-shot wait records only the ending that satisfied it first, by `Event.time` and then by event ID. An `all` records the earliest event of each branch and is satisfied at the latest of them.
- **Concurrent registration**: the same owner, subject, condition, `then`, and `recurring` should yield one `waiting` record. It keeps its own `baseline`, so report that back if the caller supplied a different one. A retry reuses its wait ID.
- **Match after both writes**: run matching after registering a wait and again after recording an event, each time once the write is committed. Whichever finishes last then sees both.
- **Recurring watches** add each new event ID to `triggered_by`. Once the follow-up is done they may return to `waiting`, but only if no event arrived that the follow-up did not cover.

---

## 4. Resume

A satisfied wait is a **notification**. It says that something happened; it does not grant permission to merge, release, post, or delete, even when the event is an approval.

| `then.mode` | On trigger |
| :--- | :--- |
| `notify` | Tell the target or the user. Start nothing. |
| `propose` | Prepare the next step, then ask before any external or destructive action. |
| `auto` | Run the instruction only within what the user has already authorized for that action. The mode field alone is not authorization. |

When delivering an instruction to `then.target`:

- Claim the delivery with a conditional update before sending, so that two watchers do not both send. If sending then fails, the wait is still `triggered` and stays in the actionable queue.
- Send only to a live agent that is ready for input. Text sent to a bare shell can run as a command, and text sent to a permission prompt can answer it.

The resuming agent re-checks the external system before acting, because the state may have changed since the event.
