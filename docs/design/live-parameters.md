# Live runtime parameters — design

Status: implemented
Date: 2027-01-01
Repositories: `flesh`, `flesh-tools`, `flesh-examples`

## Intent

Allow active node parameters—declared through the existing typed getters—to be
mutated at runtime with `flesh param set`, without changing the service
transport model.

## Runtime parameter service

Every node that declares at least one parameter automatically advertises a
built-in service:

- runtime service name: `flesh/set_parameter` (namespace/remapping rules apply
  as for any other service);
- service type: `flesh.SetParameter`;
- request type `flesh.SetParameterRequest { name: str, value: str }`;
- response type `flesh.SetParameterResponse { ok: bool, value: str,
  error: str }`;
- combined service schema id is the FNV-1a hash of the canonical service
  definition in `core/param_service.blood` (the same canonical form `.srv`
  generation uses).

The node keeps its declared `Vec<ParamMeta>` in a shared mutex-protected
`ParamState` alongside a monotonic `version`. Before `Node.start`, the
built-in service route and worker are installed only when the node has
declared parameters; it counts toward the 32-service/4096-byte service
metadata limits. The worker uses the same request/reply frames, dedup cache
and shutdown semantics as user services.

On a set request the worker looks up the declared parameter and coerces the
raw string to the declared type (bool `true`/`false`; decimal `u64`/`i64`;
finite decimal `f64` canonicalized with `format_param_f64`; `str` bounded by
`MAX_PARAM_VALUE`). Success stores the canonical value, increments the state
version, and returns `ok: true, value: <canonical>, error: ""`. Unknown names
return `ok: false, error: "unknown parameter"`; invalid values return
`ok: false, error: "invalid value"`. The handler is pure, fast and does not
block the worker's cache/shutdown path.

## Live discovery metadata

The discovery thread no longer sends one fixed metadata byte string. It
holds the shared `ParamState` plus the node's immutable name, topics,
services, clients, service activity table, actions and action activity table,
and re-encodes `FLMD` metadata v7:

- on the normal 1 s beacon cadence, and
- immediately when `ParamState.version` changes (checked each 1 ms discovery
  loop iteration), so a following `param get/list/dump` sees the new value
  without waiting a full beacon interval.

Metadata size limits are unchanged and already validated at `Node.start`;
runtime setters cannot grow the encoded section because names/types are
unchanged and values obey `MAX_PARAM_VALUE`. Discovery cleanup releases its
shared state reference; workers release theirs when joined.

## CLI

`flesh param set <node-name|id> <param-name> <value> [--timeout-ms N]`

- Discovers the target node (name or numeric/hex id; node names match with or
  without a leading `/`) within the total timeout budget, sends a service
  request to that node's advertised `flesh.SetParameter` service (selected by
  type/schema from the target node's metadata, so namespaced/remapped service
  names still work), and decodes the response.
- Prints `<name> = <canonical value>` on success. A node/parameter/service
  failure, invalid value, timeout or malformed response exits 1; usage errors
  exit 2. Negative numeric values are accepted as the value positional.
- Completion adds `set` and reuses active node/parameter candidates.
- `param get/list/dump` continue reading live discovery metadata and now show
  updated values; the active completion cache remains keyed by parameter
  names.

## Parameter watch API and CLI

`ParamState.version` also powers a blocking watch API:

- `RunningNode.param_version()` returns the current revision.
- `RunningNode.param_wait_change(since, timeout_ms)` waits on a shared
  `ParamEvents` semaphore/wait-count pair instead of polling the parameter
  state; a `param set` increments the revision and releases one permit per
  registered waiter, so multiple watchers wake immediately.
- Successful parameter changes also queue `ParamEvent {name, value, version}`
  entries in `ParamState`; the discovery thread publishes them as packed
  `ParamEvent` control frames on the fixed `flesh/parameter_event` topic
  (schema `flesh.ParameterEvent{name:str;value:str;version:u64;}`) to live
  peer addresses. This is an event stream separate from discovery metadata
  re-announcement, so watchers do not need to poll metadata.
- `flesh param watch <node> <param> [--count N] [--timeout-ms N]` first
  performs one discovery snapshot for target resolution and the initial
  canonical value, then keeps its own beacon alive and listens for
  `flesh/parameter_event` frames from the target node id. It prints each
  changed value until `--count` changes (default 1; 0 = until
  timeout/interrupt) or the optional timeout expires; the same node-name/id
  resolution as other param commands applies and timeout/missing
  node/parameter exit 1.

## Testing

- Core: built-in service round-trip updates all parameter types and returns
  invalid/unknown errors; `param_wait_change` wakes from the event semaphore;
  discovery metadata version bumps and pending parameter events emit
  immediately (covered by tools/example smoke against a real node).
- Tools: synthetic discovery + service responder verifies request encoding,
  canonical/error responses, node-by-id and negative value parsing, missing
  service, timeout and usage errors; `param watch` tests use a fake
  event-frame publisher instead of changing metadata values.
- Examples CI: launch `talker_listener`, run `flesh param set talker rate_hz`
  and verify `flesh param get`/`dump` reflect the new value.
