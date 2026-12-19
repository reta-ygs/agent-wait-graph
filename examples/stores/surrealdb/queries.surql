-- Sample SurrealQL operations for agent-wait-graph
-- Uses `wait_id` / `event_id` to store arbitrary namespaced string IDs verbatim
-- (e.g. "alice/wait-pr-102") cleanly alongside SurrealDB record IDs.

USE NS agent_wait_graph DB main;

-- 1. Register a Wait
CREATE wait CONTENT {
  wait_id: "alice/wait-pr-102",
  title: "PR #102 waiting for PR #101 merge",
  owner: "alice",
  subject: "pr:acme/app#102",
  actor: "agent",
  state: "waiting",
  recurring: false,
  visibility: "team",
  waiting_for: {
    event: "pr.merged",
    ref: "pr:acme/app#101",
    actor: "human",
    note: "Conflict on auth middleware; #101 merges first."
  },
  then: {
    mode: "propose",
    instruction: "Rebase onto main, resolve conflicts, and propose opening PR #102."
  },
  produces: [
    { event: "pr.merged", ref: "pr:acme/app#102" }
  ],
  triggered_by: [],
  created_at: time::now(),
  updated_at: time::now()
};

-- 2. Record an Event
CREATE event CONTENT {
  event_id: "alice/evt-pr-101-merged",
  type: "pr.merged",
  time: time::now(),
  ref: "pr:acme/app#101",
  source: "alice/pr-check",
  visibility: "team",
  payload: { merged_by: "bob" }
};

-- 3. Default visualization queries (active waits, triggered items, recurring watches)
SELECT * OMIT id FROM wait
  WHERE state IN ["waiting", "triggered"] OR recurring = true
  ORDER BY created_at ASC;

-- Human approval / human-blocked waits
SELECT * OMIT id FROM wait
  WHERE state = "waiting" AND waiting_for.actor = "human"
  ORDER BY created_at ASC;

-- Triggered actionable queue
SELECT * OMIT id FROM wait
  WHERE state = "triggered"
  ORDER BY updated_at DESC;

-- 4. Export non-private Exchange Bundle payload (map wait_id -> id, event_id -> id)
RETURN {
  schema_version: "0.1",
  owner: "alice",
  exported_at: time::now(),
  waits: (
    SELECT wait_id AS id, * OMIT id, wait_id
    FROM wait
    WHERE visibility != "private"
  ),
  events: (
    SELECT event_id AS id, * OMIT id, event_id
    FROM event
    WHERE visibility != "private"
    ORDER BY time DESC
    LIMIT 200
  )
};
