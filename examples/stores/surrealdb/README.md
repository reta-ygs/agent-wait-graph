# SurrealDB Store Example (`surrealkv://` local file)

This is a non-normative reference store adapter for `agent-wait-graph` using **SurrealDB** backed by a single local file (`surrealkv://`).

Why SurrealDB works well for a local environment-wide store:
- **`SCHEMALESS` tables** match `agent-wait-graph`'s Open World contract (unknown fields and custom event payloads are preserved without migrations).
- **Single local daemon over `surrealkv://`** lets multiple concurrent agents on the same host read and write safely without flat-file lock conflicts.
- **Native graph & live queries** make it easy to extend toward real-time views or a shared team hub later.

## 1. Start Local File-Backed Instance

Bind strictly to loopback (`127.0.0.1`) so the store is never exposed on the network:

```sh
mkdir -p ~/.local/share/agent-wait-graph
export SURREAL_USER=root SURREAL_PASS="$SURREAL_LOCAL_PASS"
surreal start \
  --bind 127.0.0.1:8789 \
  surrealkv://"$HOME/.local/share/agent-wait-graph/surreal.db"
```

> Keep credentials out of Git and dotfiles repositories (for example, generate a `chmod 600` local credential file on first launch). `SURREAL_USER` and `SURREAL_PASS` keep them out of the process arguments; export them in every shell that runs the commands below.

## 2. Initialize Tables and Functions

```sh
for file in schema.surql functions.surql; do
  surreal import \
    --endpoint http://127.0.0.1:8789 \
    --namespace agent_wait_graph \
    --database main \
    "$file"
done
```

Both files can be imported again at any time; existing records are kept. Tested with SurrealDB 4.0.2.

## 3. Register, Match, Finish

[`functions.surql`](functions.surql) implements the transitions in [`lifecycle.md`](../../../skills/agent-wait-graph/references/lifecycle.md). Each call is a single statement, so it runs as one transaction, and every `UPDATE` is conditional on the state it expects.

| Function | Effect | When repeated |
| :--- | :--- | :--- |
| `fn::awg::register($wait)` | Stores a new `waiting` wait. `earlier` in the result is the latest stored event that fits a part of the condition but is too old for the baseline; `earlier.complete` tells whether such old events satisfy the whole condition. | Returns the wait with the same ID, or the `waiting` one with the same owner, subject, condition, `then`, and `recurring`. |
| `fn::awg::record($event)` | Stores an event. | Returns the stored event. |
| `fn::awg::tick($owner)` | Records `time.reached` for each `time:<RFC 3339 UTC>` ref in the owner's open waits whose time has passed. `match` does this first, so a separate call is only needed to see which times were reached. | Returns nothing new. |
| `fn::awg::match($owner)` | Runs `tick`, then moves the owner's satisfied waits to `triggered` and returns them. Handles `all`, `any`, `match`, trailing `*`, and `baseline`. A one-shot wait records only the ending that satisfied it first; a recurring watch records every new event. | Returns nothing new. |
| `fn::awg::claim($owner, $wait_id, $claim)` | Reserves the delivery of a `triggered` wait to `then.target` under your random `$claim`. Returns `then` and the reserved `events`: those that no earlier claim delivered. Refused while another claim is open or has an unknown result, and once the same events have been delivered. | `changed: false`: do not send (exception below). |
| `fn::awg::settle($owner, $wait_id, $claim, $result)` | Records the result of that claim: `sent`, `unsent` (certainly not sent; can be claimed again), or `unknown` (not sent again). | `changed: false` |
| `fn::awg::finish($owner, $wait_id, $handled)` | After the follow-up work: `triggered` to `resolved`, or back to `waiting` for a recurring watch. `$handled` lists the event IDs the work covered since the previous finish; if another one arrived, nothing changes. Covered IDs are kept in `ext.handled`. | `changed: false` |
| `fn::awg::cancel($owner, $wait_id)` | `waiting` or `triggered` to `cancelled`. | `changed: false` |

- Call `match` as its own statement after **every** `register` and `record`, even when they return nothing new.
- `register` still stores the wait when it returns `earlier`. If `earlier.complete` is true and the ending you meant cannot happen again, act on it and cancel the wait; otherwise nothing would ever trigger it. If it is false, only a branch of an `all` happened before the baseline, and the wait still needs a newer event for it: do not treat the wait as ended, but register it anew with an earlier baseline if the old event should count.
- Run `match` periodically, before other sensors. Because it records reached times first, an answer that arrives after a deadline cannot win over it, even if no check ran in between. A time without an offset or in another format never fires; `queries.surql` lists it as undecidable.
- Send only if `claim` returned `changed: true`, and build the message from the `then` and `events` it returned; a separate read can miss an event that the claim covers. If the reply was lost, repeat the call with the same claim: you may send only if `delivery.claim` is yours, `delivery.state` is `sending`, and you are certain that you have not started sending. If you are not certain, settle the claim as `unknown`.
- `settle` also accepts the result of a claim already marked `unknown`, once the user has checked the target. If a sender stops before settling, settle its claim as `unknown`; the ID is in `ext.delivery.claim`. Until the user settles an `unknown` claim as `sent` or `unsent`, later events of a recurring watch are not delivered either.
- `fn::awg::leaves($condition)` returns every leaf at any depth (`event`, `ref`, `actor`, ...). Use it for blocker queries instead of reading `waiting_for` directly.
- When several endings are visible at once, the earliest event time wins, then the lowest event ID. An `all` records the earliest event of each branch and counts as satisfied at the latest of them.
- `register` and `record` reject malformed input, because one unreadable record would stop `match` for all waits of its owner. Do not create records in the tables directly.
- An existing wait keeps its `baseline`. `register` returns the stored one; if yours is newer, cancel that wait and register again with a new ID.
- Always read `state` when `changed` is `false`: an unfinished or unknown wait returns that, too.
- Concurrent registrations of the same wait write the same record ID, so only one succeeds. If you wrap calls in `BEGIN` / `COMMIT`, a concurrent writer can get a "Transaction write conflict"; repeat the same call with the same ID after a short random delay.
- A `baseline` without `observed_at` never fires here; `queries.surql` lists such waits for review.

### Pass input safely

Do not paste titles, instructions, or chat text into SurrealQL. Write the record as JSON (the same shape as in an Exchange Bundle) and pass it Base64-encoded, so no character in it can end the string:

```sh
call() {
  payload=$(base64 | tr -d '\n')
  dir=$(mktemp -d)
  (cd "$dir" && printf 'RETURN fn::awg::%s(encoding::json::decode(<string> encoding::base64::decode("%s")));\n' "$1" "$payload" |
    surreal sql --endpoint http://127.0.0.1:8789 --namespace agent_wait_graph --database main --json --hide-welcome)
  rc=$?
  rm -rf "$dir"
  return "$rc"
}

call register < wait.json
call match < owner.json

call record < event.json
call match < owner.json
```

`owner.json` holds the wait's `owner` as a JSON string, such as `"alice"`. Each `call` is a separate transaction, so `match` sees the write before it.

Decode the JSON on the server as shown, even when using the HTTP API. In SurrealDB 4.0.2, JSON variables sent to `/rpc` turn strings that look like record IDs into records, so a target such as `terminal:t5` is no longer a string.

`surreal sql` writes every statement to `history.txt` in its working directory, and Base64 is not encryption. The example therefore runs in a temporary directory and removes it. Never run `surreal sql` inside a repository.

If the server cannot be reached, `surreal sql` exits with an error and prints no result. Report the store as unknown, not as empty.

## 4. Query & Export

To try [`queries.surql`](queries.surql), pipe it to `surreal sql --multi` against a scratch database, from a scratch directory. It covers:
- Registering a `Wait`, recording an `Event` or a reached time, and matching
- Querying active waits, human-blocked waits, triggered items with their outcomes, and the attention items: stale, undecidable, overdue, ended before registration, and deliveries with an unknown result
- Claiming a delivery to `then.target` and recording its result, then finishing the wait
- Exporting a portable `Exchange Bundle` JSON (entries that are `private` or have no `visibility` are excluded, and `then.target`, `ext.target_instance`, and the delivery record are dropped because they describe a local session; review free text such as `then.instruction` and `ext` yourself). Events from `tick` have no `visibility`, so an exported wait can name one in `triggered_by` that is not in the bundle.
