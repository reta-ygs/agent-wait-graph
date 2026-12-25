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
  LET $found = SELECT event_id, time, payload FROM event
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
    RETURN { wait_id: $same_id.wait_id, state: $same_id.state, baseline: $same_id.baseline, created: false };
  };
  LET $known = SELECT wait_id, state, baseline FROM wait
    WHERE owner = $wait.owner AND subject = $wait.subject
      AND waiting_for = $wait.waiting_for AND then = $wait.then
      AND (recurring ?? false) = $recurring
    ORDER BY wait_id;
  LET $active = $known[WHERE state = "waiting"][0];
  IF $active != NONE {
    RETURN { wait_id: $active.wait_id, state: $active.state, baseline: $active.baseline, created: false };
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
  RETURN { wait_id: $wait.id, state: "waiting", baseline: $baseline, created: true };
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

DEFINE FUNCTION OVERWRITE fn::awg::match($owner: string) {
  LET $now = time::now();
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
