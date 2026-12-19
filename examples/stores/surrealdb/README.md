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
surreal start \
  --bind 127.0.0.1:8789 \
  --user root \
  --pass "$SURREAL_LOCAL_PASS" \
  surrealkv://"$HOME/.local/share/agent-wait-graph/surreal.db"
```

> Keep credentials out of Git and dotfiles repositories (for example, generate a `chmod 600` local credential file on first launch).

## 2. Initialize Schemaless Tables

```sh
surreal import \
  --endpoint http://127.0.0.1:8789 \
  --username root \
  --password "$SURREAL_LOCAL_PASS" \
  --namespace agent_wait_graph \
  --database main \
  schema.surql
```

## 3. Query & Export

See [`queries.surql`](queries.surql) for:
- Registering a `Wait`
- Recording an `Event` and matching active `Wait` records
- Querying active waits, approval bottlenecks, triggered items, and recurring watches
- Exporting a portable `Exchange Bundle` JSON (excluding `visibility = "private"` when sharing)
