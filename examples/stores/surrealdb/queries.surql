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

-- 3. Default visualization queries (active waits, triggered items, recurring watches)
SELECT * OMIT id FROM wait
  WHERE state IN ["waiting", "triggered"]
  ORDER BY created_at ASC;

-- Human approval / human-blocked waits
SELECT * OMIT id FROM wait
  WHERE state = "waiting"
    AND "human" IN array::flatten([waiting_for.actor, waiting_for.any.actor, waiting_for.all.actor])
  ORDER BY created_at ASC;

-- Triggered actionable queue
SELECT *, (SELECT event_id, type, time, source, payload.outcome AS outcome FROM event
    WHERE event_id IN $parent.triggered_by ORDER BY time ASC) AS facts
  OMIT id FROM wait
  WHERE state = "triggered"
  ORDER BY updated_at DESC;

-- Stale or undecidable waits
SELECT wait_id, title, updated_at, baseline FROM wait
  WHERE state = "waiting"
    AND ((recurring != true AND <datetime> updated_at < time::now() - 3d)
      OR (baseline != NONE AND baseline.observed_at = NONE))
  ORDER BY updated_at ASC;

-- 4. Claim the delivery to then.target, then finish once the follow-up work is done
UPDATE wait SET ext.delivered = triggered_by
  WHERE wait_id = "alice/wait-pr-102" AND owner = "alice"
    AND state = "triggered" AND ext.delivered != triggered_by
  RETURN AFTER;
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
    object::remove($row, "wait_id"),
    IF $row.then.target = NONE { { id: $row.wait_id } }
    ELSE { { id: $row.wait_id, then: object::remove($row.then, "target") } }
  )),
  events: (
    SELECT * FROM event
    WHERE (visibility ?? "private") != "private"
    ORDER BY time DESC
    LIMIT 200
  ).map(|$row| object::extend(object::remove($row, "event_id"), { id: $row.event_id }))
};
