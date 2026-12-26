-- Sample SurrealQL operations for agent-wait-graph
-- Uses `wait_id` / `event_id` to store arbitrary namespaced string IDs verbatim
-- (e.g. "alice/wait-pr-102") cleanly alongside SurrealDB record IDs.

USE NS agent_wait_graph DB main;

-- 1. Register a Wait
RETURN fn::awg::register({
  id: "alice/wait-pr-102",
  title: "PR #102 waiting for PR #101 merge",
  owner: "alice",
  subject: "pr:acme/app#102",
  actor: "agent",
  state: "waiting",
  recurring: false,
  visibility: "team",
  waiting_for: {
    any: [
      {
        event: "pr.merged",
        ref: "pr:acme/app#101",
        actor: "human",
        note: "Conflict on auth middleware; #101 merges first."
      },
      { event: "pr.closed", ref: "pr:acme/app#101", actor: "human" }
    ]
  },
  baseline: { observed_at: "2026-12-19T09:00:00Z" },
  then: {
    mode: "propose",
    target: "session:app-worker",
    instruction: "PR #102 in acme/app is a Draft that conflicts with PR #101 on the auth middleware. If #101 merged: rebase #102 onto main, resolve conflicts, verify CI, and propose marking it ready for review. If #101 closed: ask alice whether #102 can go first."
  },
  produces: [
    { event: "pr.merged", ref: "pr:acme/app#102" }
  ]
});
RETURN fn::awg::match("alice");

-- 2. Record an Event, then match
RETURN fn::awg::record({
  id: "alice/evt-pr-acme-app-101-merged",
  type: "pr.merged",
  time: "2026-12-19T11:30:00Z",
  ref: "pr:acme/app#101",
  source: "alice/pr-check",
  visibility: "team",
  payload: { outcome: "merged", merged_by: "bob" }
});
RETURN fn::awg::match("alice");

-- Match on a schedule, too: `match` first records the points in time that have been reached
RETURN fn::awg::match("alice");

-- 3. Default visualization queries (active waits, triggered items, recurring watches)
SELECT * OMIT id FROM wait
  WHERE state IN ["waiting", "triggered"]
  ORDER BY created_at ASC;

-- Human approval / human-blocked waits
SELECT * OMIT id FROM wait
  WHERE state = "waiting"
    AND "human" IN fn::awg::leaves(waiting_for).actor
  ORDER BY created_at ASC;

-- Triggered actionable queue (`ext.delivery` shows whether the instruction was sent)
SELECT *, (SELECT event_id, type, time, source, payload.outcome AS outcome FROM event
    WHERE event_id IN $parent.triggered_by ORDER BY time ASC) AS facts
  OMIT id FROM wait
  WHERE state = "triggered"
  ORDER BY updated_at DESC;

-- Stale waits (one whose time is still ahead is not stale)
SELECT wait_id, title, updated_at FROM wait
  WHERE state = "waiting" AND recurring != true
    AND <datetime> updated_at < time::now() - 3d
    AND !fn::awg::times(waiting_for).any(|$time| $time.at != NONE AND $time.at > time::now())
  ORDER BY updated_at ASC;

-- Undecidable waits: a baseline without observed_at, or a time that cannot be read
SELECT wait_id, title, updated_at, baseline FROM wait
  WHERE state = "waiting"
    AND ((baseline != NONE AND baseline.observed_at = NONE)
      OR fn::awg::times(waiting_for).any(|$time| $time.at = NONE))
  ORDER BY updated_at ASC;

-- Overdue waits: the time has passed but was never recorded, so nothing is running `match`
LET $reached = SELECT VALUE ref FROM event WHERE type = "time.reached";
SELECT wait_id, title, fn::awg::times(waiting_for) AS times FROM wait
  WHERE state = "waiting"
    AND fn::awg::times(waiting_for).any(|$time|
      $time.at != NONE AND $time.at < time::now() - 15m AND $time.ref NOT IN $reached);

-- Possibly ended before registration. `earlier.complete` true: act on it and cancel the wait, unless it can happen again.
-- False: only a branch of an `all` happened earlier, so the wait has not ended.
SELECT * FROM (
  SELECT wait_id, title, fn::awg::earlier(waiting_for, baseline) AS earlier FROM wait
    WHERE state = "waiting" AND recurring != true
) WHERE earlier != NONE;

-- Deliveries with an unknown result, including claims whose sender never reported back
SELECT wait_id, title, then.target AS target, ext.delivery AS delivery FROM wait
  WHERE state IN ["waiting", "triggered"]
    AND (ext.delivery.state = "unknown"
      OR (ext.delivery.state = "sending" AND ext.delivery.claimed_at < time::now() - 5m));

-- 4. Claim the delivery to then.target, send, and record the result under the same claim.
-- Use a new random claim for each attempt, and send only if `changed` is true (README.md covers a lost reply).
-- Build the message from `then` and `events` in this result: a separate read can miss an event that the claim covers.
RETURN fn::awg::claim("alice", "alice/wait-pr-102", "claim-7f3a");
-- "sent" | "unsent" (certainly not sent: may be claimed again) | "unknown" (do not send again)
RETURN fn::awg::settle("alice", "alice/wait-pr-102", "claim-7f3a", "sent");

-- Finish once the follow-up work is done
RETURN fn::awg::finish("alice", "alice/wait-pr-102", ["alice/evt-pr-acme-app-101-merged"]);

-- 5. Export non-private Exchange Bundle payload (map wait_id -> id, event_id -> id)
RETURN {
  schema_version: "0.1",
  owner: "alice",
  exported_at: time::now(),
  waits: (
    SELECT * FROM wait
    WHERE (visibility ?? "private") != "private"
  ).map(|$row| object::extend(
    object::extend(object::remove($row, ["wait_id", "then", "ext"]), { id: $row.wait_id }),
    object::extend(
      IF type::is_object($row.then) { { then: object::remove($row.then, "target") } } ELSE { {} },
      IF type::is_object($row.ext) {
        { ext: object::remove($row.ext, ["target_instance", "delivered", "delivery"]) }
      } ELSE { {} }
    )
  )),
  events: (
    SELECT * FROM event
    WHERE (visibility ?? "private") != "private"
    ORDER BY time DESC
    LIMIT 200
  ).map(|$row| object::extend(object::remove($row, "event_id"), { id: $row.event_id }))
};
