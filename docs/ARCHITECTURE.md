# Flesh architecture

Flesh is a transport-first robotics middleware written in Blood. Nodes use a
small typed API for control messages and tensors; the wire and runtime layers
stay independent of application code.

## Repository boundaries

| Repository | Responsibility |
| --- | --- |
| `flesh` | Core `flesh` package: wire format, transport, runtime, discovery |
| `flesh-tools` | `pulsec` (`.pulse` compiler) and the `flesh` workspace CLI |
| `flesh-examples` | Example nodes and the loopback/two-host acceptance benchmark |

The core package depends only on Blood `std`. `flesh-tools` depends only on
`std` and `pulsec`. Examples depend on the core by package name; the core
checkout is loaded per terminal as an underlay with `flesh workspace add`.

## Core source map

```text
src/
  core/
    lane.blood           Critical, BestEffort, Bulk lanes
    schema.blood         deterministic FNV-1a schema/topic ids
    message.blood        flesh.Message trait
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
    node.blood           Node, NodeConfig, Publisher/Subscriber, startup
    control.blood        UDP control receive loop and routing
    bulk.blood           TCP tensor listener/writer and shared-memory slots
    discovery.blood      UDP beacons and node/topic metadata packets
    shm.blood            same-host FFI shared-memory mapping helpers
    shm_ffi.c            tiny Linux shim for mmap/memcpy/atomics/setsockopt
```

## Wire and lanes

Every frame has a 52-byte `FLSH` header with kind, lane, sender id, topic id,
schema id, sequence, timestamp, payload length and CRC32. Control frames
(`Critical`, `BestEffort`) travel over UDP and are bounded to 1024 payload
bytes. Tensor frames (`Bulk`) travel over TCP or, for same-host peers, through
`/dev/shm` slots, and are bounded to 16 MiB per frame.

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
- Discovery, when enabled, runs in its own thread and can send `BYE` on stop.

Critical transport operations avoid allocation and network calls on the
critical receive path; tensor delivery and inference work stay on separate
threads.

## Discovery and introspection

Nodes announce themselves on UDP discovery (default port 7401) with the
original 18-byte `FLBE` beacon plus a separate `FLMD` metadata packet describing
the node name and declared topics (name, lane, schema id, published/subscribed
roles). Peers expire after 3 seconds without beacons; `BYE` removes them
immediately. Static peers from `FLESH_PEERS` remain valid without discovery,
which also supports networks where multicast is blocked.

The `flesh` CLI consumes this live metadata for `node list/info`, `topic
list/info`, and active completion candidates.

## Workspace builds

`flesh-tools` resolves `.pulse` definitions into generated Blood code under
each package's `build/generated/` directory and invokes Blood for compilation.
When a terminal has active workspaces, `flesh build`, `check`, `test`, and
`run` stage target packages together with needed dependency packages from the
loaded underlay workspaces in a temporary workspace, leaving the original
checkouts untouched.

## Related docs

- `docs/USER_GUIDE.md` — writing nodes, Pulse messages and CLI workflows
- `docs/TRANSPORT.md` — transport evolution, shared memory and bulk timeouts
- `docs/DEPLOYMENT.md` — deployment, ports, two-host notes and troubleshooting
- `flesh-tools/docs/CLI_REFERENCE.md` — complete CLI command reference
