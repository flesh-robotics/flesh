# Transport notes

Flesh V1 moves control messages over UDP datagrams and tensors over TCP
streams. After the first acceptance rounds, the transport was improved and a
same-host shared-memory path was prototyped and evaluated.

## Implemented

- **Per-topic bulk writers**: each advertised tensor topic gets its own
  writer thread with its own wake channel and TCP connection cache, so a slow
  or stalled peer on one topic cannot delay another topic. Nodes with no
  tensor publishers spawn no writer thread. The receiver demultiplexes the
  connections by `topic_id` as before.
- **Persistent bulk connections**: each bulk writer keeps one TCP connection
  per peer and reconnects after a failure instead of connecting per frame.
  Each peer frame still has a 100 ms connect timeout and a 2 s idle
  write timeout (`BULK_WRITE_TIMEOUT_NS`) that resets whenever bytes make
  progress; a stalled peer loses its frame, while a slow but progressing
  peer can finish a large frame.
- **Event-driven waits**: the UDP control receiver and the TCP bulk listener
  wait on `std.sys.Poll` instead of sleeping 1 ms in a loop. The bulk writer
  blocks on a publish wakeup channel (20 ms stop-check timeout) instead of
  polling its staging queues.
- **Discovery `BYE`**: a stopping node sends a BYE beacon so peers drop it
  immediately instead of waiting 3 s for expiry. Slot processing is ordered
  by frame sequence.

These changes cut the Flesh acceptance medians from 3-5 critical misses,
4.3 ms jitter, 51 ms tensor p99 and 510 ms sender CPU to 0 median misses
(20/30 trials clean), 1.14 ms jitter, 16.2 ms tensor p99 and 110 ms sender
CPU, with 47/47 tests passing.

## Discovery metadata

Discovery keeps its original 18-byte beacon datagram (`FLBE`, version 1)
with kind, robot id, control port and bulk port. Each node also sends a
separate metadata datagram (`FLMD`, version 7) on the same discovery port and
interval, multicast and unicast to learned beacon sources. It carries the
node name, robot id, a lifecycle state in reserved byte 5 (0 legacy/ready,
1 starting, 2 ready, 3 degraded, 4 stopping), a list of declared topics (flags for published and/or
subscribed, lane tag, topic id, schema id and topic name), declared node
parameters (name, type tag and canonical value), advertised services
(service id, combined schema id, service name and type name), advertised
service clients (service id, schema id, service name and type name), server
activity per service (calls, deduplicated retries, last caller robot id and
last/max latency microseconds), advertised actions (action id, combined
schema id, name and type name), advertised action clients (action id, schema
id, name and type name), action activity per action (goals, feedbacks,
cancels and last caller id), client-side service call counters (attempts,
successes, failures, timeouts and in-flight calls), active action goals
(action/schema, goal/client id, running or cancel-requested status and age
ms), and action client activity (attempts, successes, failures, timeouts,
in-flight and last/max latency microseconds). Parameter entries are
bounded: at most 32 parameters per node, 64-byte names, 256-byte values, a
4096-byte parameter section; service entries are bounded to 32 services,
64-byte names, 128-byte type names and a 4096-byte service section; client
entries are bounded to 32 clients, 64-byte names, 128-byte type names and a
4096-byte client section; service activity, action activity and client
activity entries are bounded to 32 each; actions are bounded to 32 entries,
64-byte names, 128-byte type names and a 4096-byte action section; at most 16
active goals and 32 action-client activity entries are announced; the total
metadata packet is at most 8192 bytes. Getters and `Node.start` fail rather
than truncating or splitting metadata. All discovery receive buffers are
8192 bytes.

Version 7 decoders accept version 1 metadata packets (empty parameters,
services, clients, activity and actions), version 2 packets (topics and
parameters), version 3 packets (services, empty clients/activity/actions),
version 4 packets (36-byte activity entries, empty actions/client activity),
version 5 packets (empty action clients), and version 6 packets (empty active
goals/action-client activity). Version 2-6 decoders reject version 7 metadata
as a bad version while the legacy beacon layout remains unchanged, so they
still see peers; there is no dual emission.
Malformed or unknown metadata (including lifecycle tags above 4) is ignored. `BYE` beacons and expiry still
remove a stopped node immediately, including its service directory entries.
The `flesh` CLI consumes this live metadata for `node list/info`, `topic
list/info`, `param get/set/watch/list/dump`, `node list/info`, `service
list/type/info/call`, `action list/info/call/cancel` and active completion
candidates, including bulk/tensor topics, services, service clients and
counters, actions, action clients, active goals and action activity,
parameters and nodes with custom `FLESH_ROBOT_ID` values, plus node lifecycle state in
`node list`/`node info`.

## Services transport

Services reuse the node's UDP control port and the existing 52-byte `FLSH`
frame (kind `Service` tag 3, lane `Service` tag 4, payload up to 60,000 bytes
per frame including a leading wrapper byte `1 = request` or `2 = response`,
CRC32 via the common frame codec). Complete service messages up to
`MAX_SERVICE_MESSAGE` (1,048,576 bytes) are split into 0x7f fragment frames
whose payload starts with a 17-byte envelope (`tag`, `message_id` u64,
`offset` u32, `total_len` u32) followed by a `FRAGMENT_CHUNK` (59,983-byte)
chunk; chunks are reassembled at the control receiver and response/action
clients with bounded state (16 in-flight messages, 4 MiB, 2 s stale expiry on
push and idle ticks; strict offset/length/total validation, duplicate chunks
ignored). Fragmented responses, action results and feedback use a 32-entry
sender retry outbox that resends every 100 ms until the receiver returns a
0x7e ACK `(message_id, acked_schema_id)`, up to 10 retries. `FrameHeader` fields carry sender robot id, service
id (same hash as topic ids), combined service schema id, client request id
(non-zero per call, reused on retries) and wall send time.

- Each advertised service owns one worker thread and a bounded request queue.
  The control receive thread validates and routes incoming request frames to
  the matching service/schema route; unknown service/schema frames are
  ignored. Workers decode the request, invoke the static handler, encode the
  response and send it from the node's control socket to the request source
  address/port. Queue overflow drops requests; the client retransmits.
- Client calls bind an ephemeral UDP socket, wait for a matching-schema server
  in the shared service directory (lowest robot id wins, mismatched servers
  ignored while a match may appear), pin to the first selected server, send
  every 100 ms until a valid response or closure of the total deadline, and
  verify sender id, endpoint address, service id, schema id and request id.
  When discovery is disabled, configured static peers from `NodeConfig.peers`
  / `FLESH_PEERS` serve as direct call endpoints in lowest-robot-id order
  (matching discovered servers take precedence), so service/action calls and
  `--peer HOST:PORT` CLI calls work without multicast.
  If only mismatched servers are seen by the deadline the call fails
  `SchemaMismatch`; no server at all fails `NoServer`; a sent request with no
  response fails `Timeout`. Messages larger than `MAX_SERVICE_MESSAGE` fail
  `TooLarge`; single frames remain capped at `MAX_SERVICE_PAYLOAD`.
- Each service worker keeps a 32-entry FIFO dedup cache keyed by
  `(client robot id, source address, request id)`. Retransmits of a completed
  request resend the cached response without rerunning the handler. Response
  send is skipped once service shutdown starts; `RunningNode.stop` and
  `Node.release` stop accepting new requests, drop queued work and join the
  in-flight handler. Async `ServiceCall` handles own their deadline/socket and
  are not cancelled by client or node release; callers consume them with
  `wait()` or `release()`.
- Nodes declaring parameters automatically advertise a built-in
  `flesh/set_parameter` service of type `flesh.SetParameter`. It shares the
  service worker/cache/shutdown machinery, updates the shared runtime
  `ParamState` (canonicalized per declared type), and increments a version.
  The discovery thread re-encodes `FLMD` v7 metadata immediately when that
  version changes (as well as on its 1 s beacon cadence), so live parameter
  values propagate to `param get/list/dump/watch` without restarting the node;
  it also publishes packed `ParamEvent {name,value,version}` frames on the
  `flesh/parameter_event` control topic to live peers for event-driven
  `flesh param watch`, and re-announces metadata immediately when action
  activity or action-client state changes.
  Service workers update server call/retry/latency counters and clients update
  call/success/failure/timeout/in-flight counters in the shared activity
  table; discovery snapshots it into the metadata activity and client-activity
  sections on every announcement.

## Actions transport

Actions reuse the UDP control port and `FrameKind.Service`/`Lane.Service`
frames (or fragments of them above 60,000 bytes) with wrapper tags in the
payload body: `1` goal request, `3` feedback, `4` result, `5` client cancel,
`6` server-side admin cancel by goal id. Goal requests carry the action's combined schema id
and a non-zero request id; feedback frames carry the feedback message schema
id and the same request id; result frames carry the action schema id and
`status` byte (`1 Succeeded`, `2 Canceled`, `3 Aborted`, `4 Rejected`)
followed by the packed result; cancel frames carry tag `5` and the request id.
Each accepted goal runs on its own handler thread (bounded to 16 active goals
per action, with finished threads reaped and inline fallback if spawning
fails), so multiple goals, feedback streams and cancels are processed
concurrently while the action worker stays responsive. Handlers are pure
static `ActionHandler` implementations: `ctx.send_feedback(...)` queues packed
feedback that the action worker transmits with the action activity counters,
and `ctx.cancelled()` observes cancel frames. Action server metadata is
advertised in `FLMD` v7 along with active action clients, active goals
(visible through `RunningNode.action_goals` and `flesh action info`) and
action client activity/latency counters, and selected by combined schema id;
goal retries are deduplicated by `(client id, source address, request id)` and
cached results are replayed. `RunningNode.cancel_action_goal` and
`flesh action cancel <action> <goal-id>` request server-side cancellation of
an active goal. `ActionClient.call` is `submit` + `wait`;
`ActionClient.submit`/`call_async` return an `ActionCall` handle with
`goal_id`, `take_feedback`, `cancel`, `wait` and prompt `release`, collecting
feedback frames (including fragmented, ACKed feedback) and the final
`ActionResult`; client attempts/successes/failures/timeouts/in-flight and
latency are announced in metadata.

## Same-host shared memory (FFI, implemented)

The same-host bulk fast path is implemented with a tiny C shim
(`src/transport/shm_ffi.c`, exported as `flesh.FleshShm`): `mmap`/`munmap`,
`memcpy` helpers for mapped memory, and acquire/release atomic 64-bit loads
and stores for slot publication. It uses FFI because Blood 0.0.28's safe
shared-memory API has no bulk writable view and its `copy_out` path measured
4.9-6.3 ms per 1.2 MB, slower than loopback TCP.

Design:

- Every subscribed tensor topic gets its own receiver-owned tmpfs file
  `/dev/shm/flesh-<bulk_port>-<topic_id>.shm` (one file per topic keeps each
  per-topic writer a single producer, so no cross-writer atomics are needed).
- Layout: 40-byte header (magic, version, slot count, slot capacity,
  receiver heartbeat), 64-byte metadata per slot (version word, frame
  length), then four 2 MiB frame slots. A slot holds one complete FLSH bulk
  frame (52-byte header | meta_len | meta | raw tensor bytes).
- Sender writer: maps the file writable, copies the frame into a slot with
  `memcpy`, publishes the frame length and then the version word with a
  release store, and sends a 1-byte UDP doorbell to the peer's bulk port.
  Frames larger than a slot, remote peers, or stale/missing files fall back
  to TCP.
- Receiver bulk listener: maps each topic's file writable, registers the
  doorbell UDP socket in the same `Poll` loop as the TCP listener, copies
  ready slots out in ascending version order with `memcpy` into a
  `TensorBuf`, verifies the version word again (torn-read guard) and the
  CRC32, routes them as usual, and refreshes a 100 ms heartbeat. A poll
  timeout scan covers lost doorbells. Files are removed on clean stop.

Programs that call `Node.start` must wrap the call in
`provide { flesh.FleshShm } { ... }` and depend on `flesh` with
`allow_ffi: true` (the examples and benchmark workload already do).

Measured on this workstation: the FFI path cut the 1.2 MB tensor p50 from
~7-11 ms (the earlier `SharedReadMap.copy_out` prototype) to ~2-5 ms under
background load; a quiet host is still needed for a clean comparison against
the TCP path (quiet-host TCP was p50 0.5-1.3 ms). Receive-buffer pooling
remains deferred: `Tensor` owns its buffer and there is no drop hook to
return buffers to a pool.

Note: later benchmark attempts on this workstation ran while unrelated
desktop jobs (Blender, Godot, RustDesk, browsers) were consuming CPUs; use a
quiet host for new comparative measurements.
