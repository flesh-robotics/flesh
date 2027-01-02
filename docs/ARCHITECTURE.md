# Flesh architecture

Flesh is a transport-first robotics middleware written in Blood. Nodes use a
small typed API for control messages and tensors; the wire and runtime layers
stay independent of application code.

## Repository boundaries

| Repository | Responsibility |
| --- | --- |
| `flesh` | Core `flesh` package: wire format, transport, runtime, discovery |
| `flesh-tools` | `msgc` (`.msg` compiler) and the `flesh` workspace CLI |
| `flesh-msgs` | Standard `common_msgs` message/service packages (`std_msgs`, `std_srvs`, `geometry_msgs`, `sensor_msgs`, `nav_msgs`) |
| `flesh-examples` | Example nodes and the loopback/two-host acceptance benchmark |

The core package depends only on Blood `std`. `flesh-tools` depends only on
`std` and `msgc`. Standard message packages depend on the core by package
name, use Flesh-native `std_msgs.Header { stamp_ns, frame_id }` and
variable-length arrays, and are loaded as a workspace underlay with
`flesh workspace add`. Examples depend on the core by package name; the core
checkout is loaded per terminal as an underlay with `flesh workspace add`.

## Core source map

```text
src/
  core/
    lane.blood           Critical, BestEffort, Bulk, Service lanes
    schema.blood         deterministic FNV-1a schema/topic ids
    message.blood        flesh.Message trait
    fragment.blood       service/action fragment reassembly and size limits
    service.blood        Service trait, ServiceHandler trait, errors and limits
    action.blood         Action trait, ActionHandler, statuses, activity, active goals and context
    param_service.blood  built-in SetParameter service request/response types
    remap.blood          launch namespace and remapping name resolution
    topic.blood          topic-name validation
    tensor.blood         Tensor buffers, dtypes and shapes
    tensor_pack.blood    tensor metadata/bytes encoding helpers
  wire/
    wire.blood           52-byte FLSH header, CRC32, frame codec
  runtime/
    latest.blood         single-slot latest-value channel
    staging.blood        bounded FIFO with oldest-drop policy
    deadline.blood       DeadlineTracker for periodic loops
    periodic.blood       PeriodicClock
    stats.blood          atomic topic counters and snapshots
  transport/
    node.blood           Node, NodeConfig, Publisher/Subscriber, services, startup, params, namespace/remap wiring
    params.blood         typed parameter metadata, coercion and limits
    fragment.blood       service/action frame fragmentation helper
    service.blood        service directory, client calls and server worker loop
    action.blood         action worker/client, feedback queue, cancellation, active goals and results
    param_service.blood  built-in parameter setter service worker
    params.blood         parameter state, wait events and event queue
    control.blood        UDP control receive loop and routing
    bulk.blood           TCP tensor listener/writer and shared-memory slots
    discovery.blood      UDP beacons and node/topic/parameter/service metadata packets
    shm.blood            same-host FFI shared-memory mapping helpers
    shm_ffi.c            tiny Linux shim for mmap/memcpy/atomics/setsockopt
```

## Wire and lanes

Every frame has a 52-byte `FLSH` header with kind, lane, sender id, topic id,
schema id, sequence, timestamp, payload length and CRC32. Control frames
(`Critical`, `BestEffort`) travel over UDP and are bounded to 1024 payload
bytes. Service request/reply and action frames (`Service` kind/lane) reuse the UDP
control port with a 60,000-byte single-frame payload cap, a leading
request/response/action tag byte, 100 ms client retries and a 32-entry
per-service/action dedup cache. Larger service/action messages up to 1 MiB
are split into 0x7f-tagged fragments (`message_id`, `offset`, `total_len`,
chunk) and reassembled with bounded state at the receiver (16 in-flight / 4
MiB / 2 s expiry); fragmented replies are retried until acknowledged by a
0x7e ACK frame. Static peers from `NodeConfig.peers`/`FLESH_PEERS` provide
direct service/action call endpoints when discovery is disabled; metadata
byte 5 carries the node lifecycle state, and running nodes can mutate declared
parameters in-process through the same state/event path as the parameter
service. Tensor
frames (`Bulk`) travel over TCP or, for same-host peers, through `/dev/shm`
slots, and are bounded to 16 MiB per frame.

The control plane is latest-wins at each subscriber: a `Latest` slot holds only
the newest datagram, and unread older values are counted as superseded. Bulk
data follows the same latest-wins intent with a small bounded staging FIFO on
the sender and a latest tensor slot on the receiver. A slow peer loses frames
rather than blocking critical publishers or subscribers.

## Threading model

- User code owns the critical loop thread (or periodic schedule). It creates
  endpoints before `Node.start` and exchanges messages through them.
- Each node starts one UDP control receive thread and one TCP bulk listener
  thread. The control thread polls the socket and routes frames into
  per-subscription latest slots; the bulk listener demultiplexes tensor frames
  by topic id.
- Each advertised tensor topic gets one bulk writer thread. The writer caches
  one TCP connection per peer, falls back to shared memory for same-host peers,
  and writes with a progress-based idle timeout so a stalled peer only loses
  its topic's frame.
- Each advertised service gets one worker thread and bounded queue; the
  control receive thread routes validated service requests to it, and the
  worker suppresses response sends once shutdown starts. `stop`/`release`
  wait for in-flight handlers before joining workers.
- Discovery, when enabled, runs in its own thread and can send `BYE` on stop.

Critical transport operations avoid allocation and network calls on the
critical receive path; tensor delivery and inference work stay on separate
threads.

## Discovery and introspection

Nodes announce themselves on UDP discovery (default port 7401) with the
original 18-byte `FLBE` beacon plus a separate `FLMD` metadata packet describing
the node name and declared topics (name, lane, schema id, published/subscribed
roles). Metadata version 2 appends the node's declared typed parameters:
name, type tag (`bool`, `u64`, `i64`, `f64`, `str`) and canonical value.
Metadata version 3 appends advertised services (service id, combined schema
id, service name and type name). Version 4 appends advertised service clients
(service name, service id, schema id and type name) and server-side activity
counters per service (calls, deduplicated retries and last caller robot id).
Version 5 extends activity with last/max latency in microseconds, adds
client-side call counters (attempts, successes, failures, timeouts, in-flight)
and adds advertised actions plus action goal/feedback/cancel activity.
Version 6 appends advertised action clients (action name, action id, schema id
and type name). Version 7 appends up to 16 active goals per packet
(`action_id`, `schema_id`, `goal_id`, `client_id`, status and age in ms) and
up to 32 action client activity entries (attempts, successes, failures,
timeouts, in-flight, last/max latency in microseconds). v7 decoders accept
v1-v7 while older decoders reject v7 without dual emission. Metadata is
bounded to 8192 bytes (at most 32
parameters, 64-byte names, 256-byte values, a 4096-byte parameter section, 32
services, 64-byte service names, 128-byte type names, a 4096-byte service
section, 32 service clients in a separate 4096-byte section, 32 service
activity entries, 32 actions in a 4096-byte section, 32 action clients in a
4096-byte section, 32 action activity entries, 16 active goals, 32 action
client activity entries and 32 service-client activity entries); oversized
metadata fails `Node.start` instead of truncating. Peers expire after 3
seconds without beacons; `BYE` removes them immediately, including service
directory entries. Static peers from `FLESH_PEERS` remain valid without
discovery for topics, which also supports networks where multicast is blocked;
service selection requires discovery metadata.

Node parameters are declared through typed getters before `Node.start`,
overridden at startup by `FLESH_PARAMS` JSON (set by `flesh run --param` or a
YAML launch file), and recorded by the node for metadata announcements.

The `flesh` CLI consumes this live metadata for `node list/info`, `topic
list/info`, `param get/set/watch/list/dump`, `service list/type/info/call`,
`action list/info/call`, and active completion candidates. Metadata is
re-encoded and re-announced immediately when a node's live parameter state or
action activity/client state changes; parameter changes also publish a
`flesh/parameter_event` control frame to live peers for event-driven
`flesh param watch`. Generated `.srv` and `.action` code comes from `msgc`; the core
implements the `Service`/`ServiceHandler` and `Action`/`ActionHandler`
traits, typed clients, service/action transport, live parameter watching and
the built-in `flesh.SetParameter` live-parameter service. `flesh topic pub`
and `topic echo` also support bulk `Tensor` JSON
(`{"dtype","shape","data"}`) for inspection and publishing.

## Workspace builds

`flesh-tools` resolves `.msg` definitions into generated Blood code under
each package's `build/generated/` directory and invokes Blood for compilation.
When a terminal has active workspaces, `flesh build`, `check`, `test`, and
`run` stage target packages together with needed dependency packages from the
loaded underlay workspaces in a temporary workspace, leaving the original
checkouts untouched. `flesh launch` always stages its build workspace so all
node entries can be built once, then starts the child processes with prefixed
logs and coordinated shutdown. Launch v2 adds namespaces, topic/service
remappings, recursive includes, conditional `enabled` nodes/includes with
boolean expressions, lifecycle/readiness hooks, log levels and log-file
redirection, respawn limits/policies and bounded exponential backoff, exit
policies, required launch arguments and per-node/global graceful shutdown
windows;
launch passes
`FLESH_NAMESPACE`/`FLESH_REMAPPINGS` to children and core resolves names via
`core/remap.blood`. Launch files are validated by the YAML subset parser in
`flesh-tools`; node working directories are the launch-owner package source
roots, not the temporary staging tree.

## Related docs

- `docs/USER_GUIDE.md` — writing nodes, messages and CLI workflows
- `docs/TRANSPORT.md` — transport evolution, shared memory and bulk timeouts
- `docs/DEPLOYMENT.md` — deployment, ports, two-host notes and troubleshooting
- `flesh-tools/docs/CLI_REFERENCE.md` — complete CLI command reference
