# Flesh services — design

Status: implemented (metadata v4 client/activity visibility; v5 counters/latency; v6 action-client extension; v7 active-goal/action-client visibility; fragmented payloads with retry/ACK; static-peer calls)
Date: 2027-01-01
Repositories: `flesh`, `flesh-tools`, `flesh-examples`

## Intent

Add ROS 2-style request/reply services to Flesh:

- `.srv` service definitions compiled by the existing `msgc` toolchain.
- Typed service servers and clients on `flesh.Node`, with blocking and
  non-blocking calls, explicit server-wait timeouts, and reply timeouts.
- Reliable request/reply over the existing node control endpoints without
  requiring a new port.
- Live discovery and CLI inspection/calling:
  `flesh service list|type|info|call`.
- Shell completion for commands, active services, and local service types.

Services are the first of three planned follow-ons. Launch v2 (namespaces,
remapping, respawn, includes) and live runtime parameters (`flesh param set`)
come afterward. Services are designed so that future parameter mutation can
be implemented as a built-in service without changing the runtime model.

## Non-goals

- Actions, goals, feedback, cancellation, or streaming calls.
- Authentication, authorization, or encryption.
- Live parameter mutation in this milestone.
- Launch namespaces, remappings, respawn policies, or includes.
- Authentication, authorization, or encryption of service/action frames.

## Service definitions and generation

### Files and syntax

Services live in `<package>/services/*.srv`. `.msg` remains the format for
topic messages in `<package>/messages/`.

```text
# services/AddTwoInts.srv
int64 a
int64 b
---
int64 sum
```

- Field syntax, comments (`#`), and type mapping are identical to `.msg`
  (`type name` or `name: type`; primitive aliases, strings, lists, and message
  type names).
- Exactly one separator line (`---` after trimming/removing comments) is
  required.
- Request and response sections may be empty; an empty section generates a
  zero-field struct.
- Field names must be unique within each section; names may repeat across the
  request and response sections.
- The file stem must be a Capitalized Blood identifier and determines the
  service type name: `AddTwoInts.srv` in package `pkg` has service type
  `pkg.AddTwoInts`.
- The service name used at runtime (`"add_two_ints"`) uses the same name rules
  as topics (non-empty, at most 64 bytes, lowercase/digits/`_`/`/`/`-`).
- Errors report `path:line:column: message` with the `.srv` file path.

### Generated Blood

`msgc` remains the single definition compiler; a new `compile_services`
entry point (plus reusable `load_service_file` and `ServiceDef` metadata)
handles `.srv` files. `flesh build`/`check`/`test`/`run`/`launch` compile both
`messages/` and `services/` into `build/generated/`.

For `AddTwoInts.srv`, the generated file is
`build/generated/add_two_ints.blood` with:

```blood
pub struct AddTwoIntsRequest { ... }   // derives bind.Pack, std.Eq, std.Show
pub struct AddTwoIntsResponse { ... }  // derives bind.Pack, std.Eq, std.Show

impl flesh.Message for AddTwoIntsRequest { fn schema_id() -> u64 { ... } }
impl flesh.Message for AddTwoIntsResponse { fn schema_id() -> u64 { ... } }

impl flesh.Service for AddTwoIntsRequest {
    fn service_type_name() -> str { "pkg.AddTwoInts" }
    fn service_schema_id() -> u64 { ... }
    fn response_schema_id() -> u64 { ... }
}
```

- CamelCase `AddTwoIntsRequest` / `AddTwoIntsResponse` matches Blood's
  existing type style; the generated request/response names are checked
  against `.msg` message names and duplicate service names so collisions
  fail with a clear generation error.
- Request/response schema ids use the existing FNV-1a message canonical form
  with their generated names. The combined service schema id hashes namespace,
  service name, canonical request fields, and canonical response fields, so a
  request/response shape or service type change is detected before a handler
  runs.
- The generated request struct carries the `flesh.Service` metadata; users
  work with the Request/Response structs directly.
- Empty request/response sections generate zero-field structs and still
  implement `bind.Pack` and `Message` with valid schema ids.

## Runtime API

### Service metadata and registration

A service registration records `ServiceMeta`:

```text
name: str                 # runtime service name, e.g. "add_two_ints"
service_id: u32           # derived from name (same hash helper as topics)
type_name: str            # "pkg.AddTwoInts"
schema_id: u64            # combined service schema id
```

`Node.advertise_service<Req, Resp, Handler>(name) -> () fails { ServiceError }`:

- `Req: bind.Pack + Message + Service`, `Resp: bind.Pack + Message`.
- `Handler: flesh.ServiceHandler<Req, Resp>` is a static handler type
  implementing `fn handle(move req: Req) -> Resp` (usually a zero-field
  struct). Blood function pointers and capturing closures cannot cross OS
  thread boundaries, so the handler is dispatched through a type instead of a
  stored `fn(Req) -> Resp` value; this also matches Blood's handler service
  convention (`http.Handler`, `grpc.ServerHandler`).
- The service is owned by the node for its lifetime; no separate server
  release handle is required. `Node.release`/`RunningNode.stop` shuts down
  service worker threads.
- Duplicate service names on one node fail with
  `ServiceError.DuplicateService`.
- `advertise_service` enforces service limits and records metadata before
  `Node.start`.

`Node.create_service_client<Req, Resp>(name) -> ServiceClient<Req, Resp>`
returns a client handle created before `Node.start` (like publishers and
subscribers). The handle shares the node's live service directory and is
released with `client.release()`.

### Calls and errors

```blood
priv struct AddTwoIntsHandler {}
impl flesh.ServiceHandler<AddTwoIntsRequest, AddTwoIntsResponse> for AddTwoIntsHandler {
    fn handle(move req: AddTwoIntsRequest) -> AddTwoIntsResponse {
        AddTwoIntsResponse { sum: req.a + req.b }
    }
}
node.advertise_service<AddTwoIntsRequest, AddTwoIntsResponse, AddTwoIntsHandler>("add_two_ints")?

let client = node.create_service_client<AddTwoIntsRequest, AddTwoIntsResponse>("add_two_ints")?
defer client.release()
let run = node.start()?
defer run.stop()

if client.wait_for_service(1000u64) {
    let response = client.call(
        AddTwoIntsRequest { a: 2, b: 3 },
        2000u64,
    )?
}
```

- `client.wait_for_service(timeout_ms) -> bool` waits up to `timeout_ms` for a
  discovered server with matching service name **and** combined schema id.
  It polls the live service directory; it does not send a request.
- `client.call(request, timeout_ms) -> Resp fails { ServiceError }` uses one
  total deadline for discovering a matching server, sending/retransmitting the
  request, and receiving the response.
  - Only servers advertising the matching service **schema id** are candidates;
    mismatched servers are ignored while a matching server might still appear.
  - If no matching server is discovered by the deadline: `NoServer` when no
    server with that service name was seen, or
    `SchemaMismatch { local, remote }` when only servers with a different
    schema were seen. If both matching and mismatched servers coexist, use a
    matching one.
  - Once a server is selected, the call is **pinned** to that server for the
    request id: retries go only to that endpoint and the response must come
    from that server id/endpoint. There is no failover to another server,
    avoiding duplicate execution of a non-idempotent handler on a second
    server. If the pinned server disappears, the call ends with `Timeout`.
  - If a request was sent but no valid response arrives before the deadline:
    `ServiceError.Timeout`.
  - Other failures: `TooLarge`, `SendFailed`, `Malformed`, `InvalidName`,
    `DuplicateService`.
- `client.call_async(request, timeout_ms) -> ServiceCall<Resp>` starts the
  same work on a background worker thread and returns immediately. The
  returned `ServiceCall<Resp>` handle exposes `wait() -> Resp fails` (waits for
  the already-running call and consumes the handle) and `release()` (cancels
  retries/closes the socket and joins the worker if the caller is discarding
  it). This gives ROS 2-style non-blocking use without changing call timeout
  semantics. `ActionClient.submit`/`call_async` provide the equivalent
  `ActionCall<Result, Feedback>` handle with streaming `take_feedback()`,
  `cancel()`, `wait()` and prompt `release()`; per-goal handler threads allow
  up to 16 concurrent goals per action server.
  - `client.release()` does not cancel outstanding calls. Each in-flight
    `ServiceCall` owns its own copy of the shared service directory, socket,
    and deadline, so it completes or times out independently and must be
    consumed by `wait()` or `release()`.
  - `RunningNode.stop()` does not cancel user-owned `ServiceCall` handles
    either; it stops discovery and service workers, while pending calls time
    out or complete on their own schedule.
- A node's own advertised services are inserted into its local service
  directory as a self entry (`robot_id = self`, control endpoint
  `127.0.0.1:<control_port>`), so a client on the same node can call a local
  service even when discovery is disabled. The self entry is removed when the
  node stops or is released; metadata discovery still ignores self packets as
  before.
- Blocking calls and service handlers run off the user's critical loop;
  callers should not invoke blocking `call()` on a critical real-time thread.

## Service transport protocol

Services use a new reliable request/reply message class on the node's UDP
control socket (no new port), with wire support added to `FrameKind` and
`Lane`:

- `FrameKind.Service` (wire tag `3`) and `Lane.Service` (wire tag `4`).
  Existing control/tensor parsing remains unchanged; older peers reject
  unknown service frames and ignore them.
- `FrameHeader` reuse:
  - `sender_id`: sender robot id;
  - `topic_id`: `service_id` (hash of service name);
  - `schema_id`: combined service schema id;
  - `seq`: client request id (non-zero, unique per call; reused on retries);
  - `send_ts_ns`: wall send time;
  - payload: one wrapper byte `1 = request` or `2 = response`, followed by the
    packed `Request`/`Response` bytes.
- `MAX_SERVICE_PAYLOAD = 60_000` bytes per frame (wrapper byte + packed
  body). Complete messages up to `MAX_SERVICE_MESSAGE = 1_048_576` bytes are
  split into fragment frames: body tag `0x7f`, 17-byte envelope
  (`tag`, `message_id` u64, `offset` u32, `total_len` u32), then a chunk of
  up to `FRAGMENT_CHUNK = 59_983` bytes. Receivers reassemble fragments with
  bounded state (16 in-flight messages, 1 MiB max message) before routing the
  original request/response wrapper byte. Requests/responses above
  `MAX_SERVICE_MESSAGE` fail `ServiceError.TooLarge`; UDP checksum/length
  and FLSH CRC validation still apply to every fragment frame. Fragment
  metadata is validated strictly (aligned offsets, exact chunk lengths,
  non-zero totals within the 1 MiB cap); duplicate chunks are ignored and
  stale assemblies expire after 2 s, both on push and on control-loop idle
  ticks (bounded to 16 in-flight messages / 4 MiB). Responses, action results
  and action feedbacks use a 32-entry sender retry outbox, resending every
  100 ms until a 0x7e fragment ACK `(message_id, acked_schema_id)` arrives
  or 10 retries are exhausted; receivers ACK each completed fragmented
  message. Fragment ACK frames use the same `Service` frame kind/lane and
  service/action schema header as the message they acknowledge.

### Reliability and server execution

- A client call uses a fresh ephemeral UDP socket. It sends the request to the
  selected server's control endpoint and retransmits the same request id every
  100 ms until a valid matching response arrives or the total deadline expires.
  Timeout 0 means no waiting beyond the initial send/check behavior. Request
  ids are non-zero random 64-bit values generated per call (retries reuse the
  same id), so a restarted client process cannot accidentally collide with a
  retained server dedup entry.
- The server's control receive thread routes incoming service request frames
  to a registered service worker queue. Unknown service/schema frames are
  ignored (clients time out).
- Each advertised service has one dedicated worker thread and queue. It
  decodes the request, invokes the static handler implementation, encodes the
  response, and sends
  the response frame back to the client's request source address/port using
  the node's control socket (so the response comes from the server control
  port).
- Duplicate request handling is idempotent per request: each service worker
  keeps a bounded cache (32 entries) keyed by
  `(client_robot_id, source addr/port, request_id)`. A retransmit of an
  already-completed request resends the cached response without invoking the
  handler again. Cache entries are FIFO-evicted.
- One service worker per service serializes handler execution for that
  service (single-threaded executor semantics); different services on the
  same node run independently.
- Server queue overflow drops the request; the client retransmit covers it.
- A handler's response is sent only if the service is still running and the
  response encodes within `MAX_SERVICE_MESSAGE`; larger responses are
  fragmented and the full packed response is cached for retransmit replay.
- Shutdown semantics: `RunningNode.stop()`/`Node.release()` stops accepting
  new service requests and drops queued but unstarted requests, then waits for
  any currently executing handler to return before joining the service
  worker. Handlers have no cooperative cancellation; shutdown therefore waits
  for in-flight handlers (ROS 2 executor join semantics).

### Server discovery and timeouts

The existing UDP discovery metadata packet is extended to version 4. Version
3 added the service section after topics and parameters; version 4 appends
service client registrations and server activity counters:

```text
u16 service_count
repeat service_count:
    u32 service_id
    u64 schema_id
    u16 name_len
    u16 type_len
    name bytes
    type bytes
u16 client_count
repeat client_count:
    u32 service_id
    u64 schema_id
    u16 name_len
    u16 type_len
    name bytes
    type bytes
u16 activity_count
repeat activity_count:
    u32 service_id
    u64 schema_id
    u64 calls
    u64 retries
    u64 last_client_id
```

- Limits: 32 services/node, 32 clients/node, 32 activity entries, service and
  client names ≤ 64 bytes, type names ≤ 128 bytes, each of the service and
  client sections ≤ 4096 bytes, total metadata packet ≤ 8192 bytes (existing
  limits unchanged). `advertise_service` and `create_service_client` fail
  `TooLarge` when their count/name/type/section limits are exceeded;
  `Node.start` still fails if the complete metadata packet exceeds 8192 bytes.
- Version 4 decoders accept v1 (empty parameters/services/clients/activity),
  v2 (topics+params), v3 (services, empty clients/activity) and v4. Version 2
  and 3 readers reject v4 metadata as `BadVersion`; beacons and `BYE` remain
  unchanged, no dual emission.
- Core discovery updates a shared `ServiceDirectory` from accepted v3/v4
  metadata: server robot id, host, control port, service id, type name, and
  schema id. Entries are removed on `BYE` or peer expiry.
- Clients are registered in node metadata by `create_service_client` (name,
  service id, schema id and type name); the discovery thread advertises them
  with the service list. Server-side activity counters live in a shared
  `ServiceActivityTable`: service workers increment `calls` when a handler
  runs and `retries` when a retransmit is answered from the dedup cache, and
  record the last caller robot id. Discovery snapshots the table into each
  metadata announcement (including the 1 s beacon and immediate param-change
  re-announcement).
- A client with multiple matching servers chooses the lowest robot id
  deterministically. Configured static peers (`NodeConfig.peers` /
  `FLESH_PEERS`, excluding self) are available as direct call endpoints when
  no matching discovered server exists: `wait_for_service`, service calls,
  action calls and `--peer HOST:PORT` CLI calls work with discovery disabled.
  The lowest-id static peer wins when multiple are configured, and static
  peers are not removed by discovery `BYE`/expiry. Discovered matching
  servers still take precedence over static peers.
- `wait_for_service` and the server-discovery phase of `call` poll the live
  service directory while respecting the call deadline.
- `RunningNode.service_stats(service_id, schema_id)` exposes the node's latest
  activity counters for tests and application introspection.

### Metadata v5 counters/latency extension

Metadata version 5 keeps the v4 sections and extends them: activity entries
carry last/max latency in microseconds, and three new sections advertise
client-side service call counters (attempts, successes, failures, timeouts,
in-flight), actions, and action goal/feedback/cancel activity. Version 6
appends advertised action clients. Core service
workers record request latency around handler execution; `ServiceClient.call`
and `call_async` record client attempts/successes/timeouts/failures/in-flight
in the shared activity table. Older v4 decoders still accept v1-v4 metadata
and reject v5 as a bad version.

## CLI and completion

New top-level command `flesh service`:

```sh
flesh service list [--timeout-ms N]
flesh service type <service> [--timeout-ms N]
flesh service info <service> [--timeout-ms N]
flesh service call <service> <Package.Service> <json> [--timeout-ms N] [--peer HOST:PORT]
```

- Output/behavior mirrors the inspect commands: live discovery metadata is
  read through the existing observation machinery; default timeout 1300 ms.
- `service list` groups active servers and clients by `(service name, type,
  schema id)` and prints one row per group with SERVICE, TYPE, SCHEMA (hex),
  SERVERS, CLIENTS and CALLS (sum of server calls) columns; the same service
  name with differing types/schemas appears on separate rows, and client-only
  services appear with zero servers. Empty result prints a “No active services
  found” line.
- `service type` prints only `package.Service` when all active servers for
  that service name agree on a single type name; multiple type names exit 1
  with the variants listed. Same type name with different schema ids still
  prints that type; schema disagreements are reported by `info`/`call`.
- `service info` prints service id and one section per distinct
  `(type, schema id)` group with its active servers (node name/id, host,
  control port, calls/retries and last caller) and active clients (node
  name/id, host and control port), so conflicting active servers and clients
  are all visible.
- `service call` finds the local `.srv` definition in current/active
  workspaces to encode the JSON request and decode the response. It waits for
  a matching server up to the total `--timeout-ms` budget, then uses the same
  request/retry protocol as the core client; `--peer HOST:PORT` bypasses
  discovery and targets that control endpoint directly. Fragment ACKs are
  sent for fragmented responses. The response prints one `field: value` line
  per response field (nothing for an empty response); missing server/schema
  mismatch/timeout/decode errors exit 1, usage errors exit 2.
  `--timeout-ms` covers both server wait and response wait.
- JSON request values follow the existing `flesh topic pub` encoding rules.
- Completion adds `service` plus its subcommands/flags, completes active
  service names for `type`/`info`/`call`, and completes local
  `Package.Service` type names for the second `service call` positional.
- The active completion cache is extended with live service entries
  (`service`, type, and node metadata) for both servers and clients, so
  service completion (including client-only services) is available without a
  fresh discovery window; cache TTL stays 2000 ms.

## Build and tooling integration

- `msgc` gets `ServiceDef`, `load_service_file`, `compile_services`, and
  schema/canonical helpers. Existing message compilation and `Message`
  `schema_id` behavior are unchanged.
- `flesh/src/main.blood` `generate_all` compiles `messages/` and `services/`
  when those directories exist, regenerating both into `build/generated/`;
  `flesh list`/package discovery remains unchanged.
- `flesh-tools` gains service definition collection (for `call` and type
  completion) analogous to `collect_messages`.
- Core adds `services.blood`, service wire/transport support, discovery
  metadata v5 fields (services, clients, activity, latency, client counters,
  actions) and directory parsing, and `Service` trait/error types.
- Examples add a small `examples/add_two_ints` package (`AddTwoInts.srv`,
  server node, client node) and CI smoke coverage; existing examples remain
  unchanged.

## Testing

- `msgc`/generation: valid `.srv` with both sections, empty request, empty
  response, comments, multiple `---`/missing `---`, duplicate fields,
  unknown/bad field syntax, capitalization errors, generated schema ids and
  empty struct compilation; collision with `.msg` names fails clearly.
- Core: schema/encode/decode unit tests; loopback request/reply with multiple
  services per node, multiple clients, empty request/response, large payload
  boundary, retry/dedup (handler invoked once on duplicate request id),
  no-server timeout, server wait timeout, response timeout, schema mismatch,
  handler slow/pending, stop/release cleanup, async handle wait/release, and
  metadata v1/v2/v3/v4 compatibility and size limits.
- Tools: metadata v5/v7 parsing and `service list/type/info` output/errors,
  large fragmented `service call` request/response round-trips (including
  ACK emission), `--peer` discovery-free calls, `service call` JSON
  encode/decode and timeout/no-server/schema errors
  against a synthetic UDP service responder, local `.srv` lookup, and
  completion candidates/cache.
- Examples CI: build the service example, start server/client, verify a
  service response and `flesh service list/type/call` output.
