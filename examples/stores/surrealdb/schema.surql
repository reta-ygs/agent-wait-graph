-- agent-wait-graph minimal schemaless setup for SurrealDB (v2/v3)
-- Preserves Open World extensibility: only lightweight indexes are declared.

OPTION IMPORT;

DEFINE NAMESPACE IF NOT EXISTS agent_wait_graph;
USE NS agent_wait_graph;
DEFINE DATABASE IF NOT EXISTS main;
USE DB main;

-- Waits (subscriptions / waiting contracts)
DEFINE TABLE IF NOT EXISTS wait SCHEMALESS;
DEFINE INDEX IF NOT EXISTS wait_id_unique ON TABLE wait COLUMNS wait_id UNIQUE;
DEFINE INDEX IF NOT EXISTS wait_state_idx ON TABLE wait COLUMNS state;
DEFINE INDEX IF NOT EXISTS wait_owner_idx ON TABLE wait COLUMNS owner;
DEFINE INDEX IF NOT EXISTS wait_subject_idx ON TABLE wait COLUMNS subject;

-- Events (immutable observed or reported fact envelopes)
DEFINE TABLE IF NOT EXISTS event SCHEMALESS;
DEFINE INDEX IF NOT EXISTS event_id_unique ON TABLE event COLUMNS event_id UNIQUE;
DEFINE INDEX IF NOT EXISTS event_type_ref_idx ON TABLE event COLUMNS type, ref;
DEFINE INDEX IF NOT EXISTS event_time_idx ON TABLE event COLUMNS time;
