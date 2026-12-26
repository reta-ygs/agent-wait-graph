OPTION IMPORT;

USE NS agent_wait_graph DB main;

DEFINE FUNCTION OVERWRITE fn::awg::valid($condition: any) {
  IF !type::is_object($condition)
    OR array::len([$condition.event, $condition.any, $condition.all].filter(|$kind| $kind != NONE)) != 1 {
    RETURN false;
  };
  IF $condition.event != NONE {
    RETURN type::is_string($condition.event) AND $condition.event != ""
      AND ($condition.ref = NONE OR type::is_string($condition.ref))
      AND ($condition.match = NONE OR type::is_object($condition.match));
  };
  LET $children = $condition.any ?? $condition.all;
  IF !type::is_array($children) OR $children = [] {
    RETURN false;
  };
  RETURN $children.all(|$child| fn::awg::valid($child));
};

DEFINE FUNCTION OVERWRITE fn::awg::leaf($condition: object, $since: option<datetime>, $seen: array) {
  LET $ref = $condition.ref;
  LET $prefix = IF type::is_string($ref) AND string::ends_with($ref, "*") {
    string::slice($ref, 0, string::len($ref) - 1)
  } ELSE { NONE };
  LET $match = object::entries($condition.match ?? {});
  LET $found = SELECT event_id, type, time, payload FROM event
    WHERE type = $condition.event
      AND ($ref = NONE OR ref = $ref OR ($prefix != NONE AND string::starts_with(ref ?? "", $prefix)))
      AND ($since = NONE OR <datetime> time > $since)
      AND event_id NOT IN $seen
    ORDER BY time ASC, event_id ASC;
  RETURN $found.filter(|$event| $match.all(|$pair| ($event.payload ?? {})[$pair[0]] = $pair[1]));
};

DEFINE FUNCTION OVERWRITE fn::awg::facts($condition: object, $since: option<datetime>, $seen: array) {
  IF type::is_array($condition.any) {
    LET $parts = $condition.any.map(|$child| fn::awg::facts($child, $since, $seen));
    RETURN array::distinct(array::flatten($parts));
  };
  IF type::is_array($condition.all) {
    LET $parts = $condition.all.map(|$child| fn::awg::facts($child, $since, $seen));
    RETURN IF $parts.any(|$part| array::len($part) = 0) { [] } ELSE { array::distinct(array::flatten($parts)) };
  };
  RETURN fn::awg::leaf($condition, $since, $seen).map(|$event| $event.event_id);
};

DEFINE FUNCTION OVERWRITE fn::awg::first($condition: object, $since: option<datetime>) {
  IF type::is_array($condition.any) {
    LET $ends = $condition.any.map(|$child| fn::awg::first($child, $since)).filter(|$end| $end != NONE);
    RETURN array::sort($ends)[0];
  };
  IF type::is_array($condition.all) {
    LET $ends = $condition.all.map(|$child| fn::awg::first($child, $since));
    IF $ends.any(|$end| $end = NONE) {
      RETURN NONE;
    };
    LET $last = array::last(array::sort($ends));
    RETURN [$last[0], $last[1], array::distinct(array::flatten($ends.map(|$end| $end[2])))];
  };
  LET $found = fn::awg::leaf($condition, $since, [])[0];
  RETURN IF $found = NONE { NONE } ELSE { [<datetime> $found.time, $found.event_id, [$found.event_id]] };
};

DEFINE FUNCTION OVERWRITE fn::awg::leaves($condition: any) {
  IF !type::is_object($condition) {
    RETURN [];
  };
  LET $children = $condition.any ?? $condition.all;
  RETURN IF type::is_array($children) {
    array::flatten($children.map(|$child| fn::awg::leaves($child)))
  } ELSE { [$condition] };
};

DEFINE FUNCTION OVERWRITE fn::awg::times($condition: any) {
  RETURN fn::awg::leaves($condition).filter(|$leaf| $leaf.event = "time.reached").map(|$leaf| {
    LET $ref = <string> ($leaf.ref ?? "");
    LET $text = IF string::starts_with($ref, "time:") { string::slice($ref, 5) } ELSE { "" };
    LET $complete = string::matches($text, "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([.][0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})$");
    RETURN { ref: $leaf.ref, at: IF $complete AND string::is_datetime($text) { <datetime> $text } ELSE { NONE } };
  });
};

DEFINE FUNCTION OVERWRITE fn::awg::ended($condition: any, $until: datetime) {
  IF type::is_array($condition.any) {
    RETURN $condition.any.any(|$child| fn::awg::ended($child, $until));
  };
  IF type::is_array($condition.all) {
    RETURN $condition.all.all(|$child| fn::awg::ended($child, $until));
  };
  RETURN fn::awg::leaf($condition, NONE, []).any(|$event| <datetime> $event.time <= $until);
};

DEFINE FUNCTION OVERWRITE fn::awg::earlier($condition: any, $baseline: any) {
  IF $baseline.observed_at = NONE {
    RETURN NONE;
  };
  LET $since = <datetime> $baseline.observed_at;
  LET $old = array::flatten(fn::awg::leaves($condition).map(|$leaf| fn::awg::leaf($leaf, NONE, [])))
    .filter(|$event| <datetime> $event.time <= $since)
    .map(|$event| [<datetime> $event.time, $event.event_id, $event.type, $event.payload.outcome]);
  LET $last = array::last(array::sort($old));
  RETURN IF $last = NONE { NONE } ELSE {
    {
      event_id: $last[1], type: $last[2], time: $last[0], outcome: $last[3],
      complete: fn::awg::ended($condition, $since)
    }
  };
};

DEFINE FUNCTION OVERWRITE fn::awg::register($wait: object) {
  IF !type::is_string($wait.id) OR !type::is_string($wait.owner) OR !type::is_string($wait.subject)
    OR ($wait.state ?? "waiting") != "waiting" {
    THROW "register needs id, owner, subject, and state waiting";
  };
  IF !fn::awg::valid($wait.waiting_for) {
    THROW "waiting_for is not a valid condition";
  };
  IF $wait.baseline != NONE AND !type::is_object($wait.baseline) {
    THROW "baseline must be an object";
  };
  LET $recurring = $wait.recurring ?? false;
  LET $same_id = (SELECT * FROM wait WHERE wait_id = $wait.id)[0];
  IF $same_id != NONE {
    IF $same_id.owner != $wait.owner OR $same_id.subject != $wait.subject
      OR $same_id.waiting_for != $wait.waiting_for OR $same_id.then != $wait.then
      OR ($same_id.recurring ?? false) != $recurring {
      THROW "wait id already belongs to a different wait";
    };
    RETURN {
      wait_id: $same_id.wait_id, state: $same_id.state, baseline: $same_id.baseline, created: false,
      earlier: fn::awg::earlier($wait.waiting_for, $same_id.baseline)
    };
  };
  LET $known = SELECT wait_id, state, baseline FROM wait
    WHERE owner = $wait.owner AND subject = $wait.subject
      AND waiting_for = $wait.waiting_for AND then = $wait.then
      AND (recurring ?? false) = $recurring
    ORDER BY wait_id;
  LET $active = $known[WHERE state = "waiting"][0];
  IF $active != NONE {
    RETURN {
      wait_id: $active.wait_id, state: $active.state, baseline: $active.baseline, created: false,
      earlier: fn::awg::earlier($wait.waiting_for, $active.baseline)
    };
  };
  LET $key = crypto::sha256(<string> [
    $wait.owner, $wait.subject, $wait.waiting_for, $wait.then, $recurring, $known.wait_id
  ]);
  LET $baseline = IF $wait.baseline.observed_at != NONE {
    object::extend($wait.baseline, { observed_at: <datetime> $wait.baseline.observed_at })
  } ELSE { $wait.baseline };
  LET $now = time::now();
  CREATE type::record("wait", $key) CONTENT object::extend(object::remove($wait, "id"), {
    wait_id: $wait.id,
    state: "waiting",
    baseline: $baseline,
    triggered_by: [],
    created_at: <datetime> ($wait.created_at ?? $now),
    updated_at: $now
  });
  RETURN {
    wait_id: $wait.id, state: "waiting", baseline: $baseline, created: true,
    earlier: fn::awg::earlier($wait.waiting_for, $baseline)
  };
};

DEFINE FUNCTION OVERWRITE fn::awg::record($event: object) {
  IF !type::is_string($event.id) OR !type::is_string($event.type) OR $event.time = NONE
    OR ($event.ref != NONE AND !type::is_string($event.ref))
    OR ($event.payload != NONE AND !type::is_object($event.payload)) {
    THROW "record needs id, type, and time; ref must be a string and payload an object";
  };
  LET $known = (SELECT * FROM event WHERE event_id = $event.id)[0];
  IF $known != NONE {
    IF $known.type != $event.type OR $known.ref != $event.ref {
      THROW "event id already belongs to a different fact";
    };
    RETURN { event_id: $event.id, created: false };
  };
  CREATE type::record("event", crypto::sha256($event.id))
    CONTENT object::extend(object::remove($event, "id"), {
      event_id: $event.id,
      time: <datetime> $event.time
    });
  RETURN { event_id: $event.id, created: true };
};

DEFINE FUNCTION OVERWRITE fn::awg::tick($owner: string) {
  LET $now = time::now();
  LET $conditions = SELECT VALUE waiting_for FROM wait
    WHERE owner = $owner AND (state = "waiting" OR (recurring = true AND state = "triggered"));
  LET $due = array::distinct(array::flatten($conditions.map(|$condition| fn::awg::times($condition)))
    .filter(|$time| $time.at != NONE AND $time.at <= $now));
  RETURN $due.map(|$time| fn::awg::record({
    id: $owner + "/evt-" + $time.ref,
    type: "time.reached",
    time: $time.at,
    ref: $time.ref,
    source: $owner + "/clock",
    payload: { outcome: "reached", recorded_at: $now }
  })).filter(|$event| $event.created);
};

DEFINE FUNCTION OVERWRITE fn::awg::match($owner: string) {
  LET $now = time::now();
  LET $reached = fn::awg::tick($owner);
  LET $due = (SELECT id, wait_id, state, triggered_by,
      IF recurring = true {
        fn::awg::facts(
          waiting_for,
          IF baseline.observed_at = NONE { NONE } ELSE { <datetime> baseline.observed_at },
          triggered_by ?? []
        )
      } ELSE {
        fn::awg::first(
          waiting_for,
          IF baseline.observed_at = NONE { NONE } ELSE { <datetime> baseline.observed_at }
        )[2] ?? []
      } AS facts
    FROM wait
    WHERE owner = $owner
      AND (baseline = NONE OR baseline.observed_at != NONE)
      AND (state = "waiting" OR (recurring = true AND state = "triggered"))
  )[WHERE array::len(facts) > 0];
  RETURN $due.map(|$item| (UPDATE $item.id SET
      state = "triggered",
      triggered_by = array::union(triggered_by ?? [], $item.facts),
      updated_at = $now
    WHERE state = $item.state AND triggered_by = $item.triggered_by
    RETURN VALUE { wait_id: wait_id, state: state, triggered_by: triggered_by, then: then })[0]
  );
};

DEFINE FUNCTION OVERWRITE fn::awg::claim($owner: string, $wait_id: string, $claim: string) {
  LET $changed = (UPDATE wait SET
      ext.delivery = {
        state: "sending", claim: $claim, claimed_at: time::now(),
        events: array::complement(triggered_by, array::concat(ext.delivered ?? [], ext.handled ?? []))
      },
      ext.delivered = array::union(ext.delivered ?? [], triggered_by)
    WHERE wait_id = $wait_id AND owner = $owner AND state = "triggered"
      AND array::len(array::complement(triggered_by, array::concat(ext.delivered ?? [], ext.handled ?? []))) > 0
      AND ext.delivery.state NOT IN ["sending", "unknown"]
    RETURN AFTER)[0];
  LET $current = $changed ?? (SELECT * FROM wait WHERE wait_id = $wait_id AND owner = $owner)[0];
  RETURN {
    wait_id: $wait_id, state: $current.state, delivery: $current.ext.delivery, changed: $changed != NONE,
    events: $current.ext.delivery.events ?? [], then: $current.then
  };
};

DEFINE FUNCTION OVERWRITE fn::awg::settle($owner: string, $wait_id: string, $claim: string, $result: string) {
  IF $result NOT IN ["sent", "unsent", "unknown"] {
    THROW "result must be sent, unsent, or unknown";
  };
  LET $changed = (UPDATE wait SET
      ext.delivered = IF $result = "unsent" { array::complement(ext.delivered, ext.delivery.events) } ELSE { ext.delivered },
      ext.delivery.state = $result,
      ext.delivery.settled_at = time::now()
    WHERE wait_id = $wait_id AND owner = $owner AND ext.delivery.claim = $claim
      AND ext.delivery.state IN ["sending", "unknown"] AND ext.delivery.state != $result
    RETURN AFTER)[0];
  LET $current = $changed ?? (SELECT * FROM wait WHERE wait_id = $wait_id AND owner = $owner)[0];
  RETURN { wait_id: $wait_id, state: $current.state, delivery: $current.ext.delivery, changed: $changed != NONE };
};

DEFINE FUNCTION OVERWRITE fn::awg::finish($owner: string, $wait_id: string, $handled: array) {
  LET $changed = (UPDATE wait SET
      state = IF recurring = true { "waiting" } ELSE { "resolved" },
      ext.handled = triggered_by,
      updated_at = time::now()
    WHERE wait_id = $wait_id AND owner = $owner AND state = "triggered"
      AND array::len(array::complement(triggered_by, array::concat(ext.handled ?? [], $handled))) = 0
    RETURN AFTER)[0];
  LET $current = $changed ?? (SELECT * FROM wait WHERE wait_id = $wait_id AND owner = $owner)[0];
  RETURN { wait_id: $wait_id, state: $current.state, changed: $changed != NONE };
};

DEFINE FUNCTION OVERWRITE fn::awg::cancel($owner: string, $wait_id: string) {
  LET $changed = (UPDATE wait SET state = "cancelled", updated_at = time::now()
    WHERE wait_id = $wait_id AND owner = $owner AND state IN ["waiting", "triggered"]
    RETURN AFTER)[0];
  LET $current = $changed ?? (SELECT * FROM wait WHERE wait_id = $wait_id AND owner = $owner)[0];
  RETURN { wait_id: $wait_id, state: $current.state, changed: $changed != NONE };
};
