# Flesh

Flesh is a Blood-native robotics middleware with three goals:

1. **AI-aware transport**: tensors are a first-class endpoint type with their
   own Bulk lane, separate from control messages, so camera images and other
   large payloads never sit in front of control deadlines.
2. **Real-time inside each robot**: every node runs its critical loop on a
   dedicated thread while inference and transport workers sit beside it, so a
   100 Hz control loop keeps its deadline when workers are saturated.
3. **Fast multi-robot communication**: peer-to-peer frames over UDP
   (control plane) and TCP (bulk plane) on Ethernet or WiFi, with optional
   UDP multicast beacon discovery and a static-peer fallback.

Flesh is a standalone middleware: robot code is written in Blood against
Flesh's `Node` API, not bridged to ROS 2. A ROS 2 Jazzy baseline lives only
in `bench/acceptance/` for comparison.

## Workspace layout

```
package.blood, workspace.blood   core package `flesh` (caps: Clock, Net, Scheduler); src: "."
src/
  core/        foundational types: VERSION, Lane, schema/topic identity,
               Tensor/TensorBuf + Pack impl, packed message helpers
    lib.blood, lane.blood, schema.blood, topic.blood,
    tensor.blood, tensor_pack.blood, message.blood
  wire/        FLSH 52-byte frame header, CRC32 IEEE, encode/decode
    wire.blood
  runtime/     in-process primitives: latest-value mailbox, drop-oldest
               staging queue, deadline tracker, periodic clock, topic stats
    latest.blood, staging.blood, deadline.blood, periodic.blood, stats.blood
  transport/   UDP control plane, TCP bulk tensor plane, FFI same-host
               shared-memory slots, discovery beacons and peer table, Node
               and typed endpoints
    control.blood, bulk.blood, discovery.blood, node.blood,
    shm.blood, shm_ffi.c
tests/         all `flesh` tests, mirroring src/ subdirectories
  core/        version_tests, tensor_tests, message_tests
  wire/        wire_tests
  runtime/     latest_tests, deadline_tests, periodic_tests, stats_tests,
               isolation_tests
  transport/   discovery_tests, node_control_tests, node_tensor_tests,
               node_discovery_tests
examples/two_robot/              two-robot demo, run_local.sh, runbook
examples/talker_listener/        minimal talker/listener pair (ROS 2 tutorial style)
examples/minimal_node/           minimal custom-message publisher node
bench/acceptance/                Flesh workload (src/ + tests/), ROS 2 baseline,
                                 orchestrator, RESULTS.md
docs/superpowers/specs/          approved design spec
docs/superpowers/plans/          implementation plan
docs/DEPLOYMENT.md               Linux deployment, ports, two-host notes
```

The root `package.blood` sets `src: "."` so the top-level `tests/` directory
belongs to the `flesh` package beside `src/`; workspace members under
`examples/` and `bench/` have their own `package.blood` and stay separate
packages.

## Toolchain

- Blood **0.0.28** (pinned, unmodified)
- Clang 16 or newer (`$BLOOD_CC` may point to it)
- Linux x86-64 or arm64

If Blood or Clang are installed under `~/.local/bin`, put them on `PATH`
first (`export PATH="$HOME/.local/bin:$PATH"`).

## Quickstart

From the repository root:

```sh
blood check
blood test
./examples/two_robot/run_local.sh
./examples/talker_listener/run_local.sh
```

To try the basic talker/listener pair interactively, run
`blood run talker_listener.listener.main` in one terminal and
`blood run talker_listener.talker.main` in another (see
`examples/talker_listener/README.md`).

Run the acceptance comparison on loopback (build the Flesh benchmark binary
first):

```sh
(cd bench/acceptance/flesh_workload && blood build bench_flesh.main -o .build/bench_flesh)
(cd bench/acceptance && python3 run_acceptance.py --trials 1 --seconds 2)
```

`run_acceptance.py` writes `bench/acceptance/RESULTS.md` and exits 0 iff the
pass rules hold (a 1-trial/2 s run is a smoke test; use `--trials 30
--seconds 5` for the full report).

## V1 API overview

Messages are plain Blood structs that derive `bind.Pack`; endpoints are typed
by the message, and the schema id is a 64-bit FNV-1a hash of a canonical
string (`schema_id("my.Msg.v1")`).

```blood
namespace robot

@derive(bind.Pack, std.Eq, Copy, std.Show)
pub struct DriveCmd {
    pub seq: u64,
    pub vx: f32,
    pub omega: f32,
}

// Inside a node setup function (error cleanup elided; see examples/two_robot):
let peers: Vec<flesh.PeerConfig> = [
    flesh.PeerConfig { robot_id: 2, host: "192.168.1.20", control_port: 17461, bulk_port: 17462 },
]
let cfg = flesh.NodeConfig {
    robot_id: 1,
    control_port: 17460,
    bulk_port: 17463,
    discovery_port: 0,        // 0 disables beacons; e.g. 7401 enables discovery
    peers,
}
let node = flesh.Node.new(cfg)?
let cmd: flesh.Publisher<DriveCmd> =
    node.advertise<DriveCmd>("cmd", flesh.Lane.Critical, 0x4242)?
let camera: flesh.TensorPublisher = node.advertise_tensor("camera")?
let run = node.start()?          // UDP control, TCP bulk, optional discovery threads
defer run.stop()

// Publish a control message and a 480x640 F32 frame on the Bulk lane:
cmd.publish(DriveCmd { seq: 1, vx: 0.5, omega: 0.1 })?
let shape: Vec<u64> = [480, 640]
let frame = flesh.Tensor.zeros(flesh.DType.F32, move shape)?
camera.publish(move frame)?      // queues (capacity 2, drop-oldest); never blocks on TCP
```

The sketch omits error cleanup: fallible setup steps fail with
`std.sys.IoError` or `TopicError`, and `node`/endpoints must be released on
error paths (the demo uses explicit `try ... catch` blocks and `defer`).
The receiving side mirrors it with `node.subscribe<DriveCmd>("cmd",
flesh.Lane.Critical, 0x4242)` and `node.subscribe_tensor("camera")`; `take()`
/ `take_envelope()` return the newest control message (decoded, with `seq`,
`send_ts_ns`, `recv_wall_ns`), and `take_latest()` /
`take_latest_envelope()` return the newest tensor or `TensorEnvelope`.
`stats()` on either side returns a `StatsSnapshot` (sent, received, gaps,
superseded, dropped, rejected, staleness, deadline misses).

Key types and helpers:

- `Tensor`, `DType`, `TensorBuf`: typed shape + byte buffer; `zeros`,
  `with_buf`, `bytes`, `bytes_mut`, `numel`, `byte_len`.
- `Lane`: `Critical` and `BestEffort` run on UDP control (max 1024-byte
  payload), `Bulk` runs on TCP streams (max 16,777,216-byte frames) and is
  the lane used by `TensorPublisher` / `TensorSubscriber`.
- `NodeConfig` / `PeerConfig`: robot id, control/bulk ports, discovery
  port, static peers. Publishers send to the union of static and live
  discovered peers, excluding the node's own robot id.
- `MessageEnvelope<M>` and `TensorEnvelope`: value plus `seq`,
  `send_ts_ns`, `recv_wall_ns`.
- `DeadlineTracker`, `PeriodicClock`: deadline miss/worst-late accounting
  and periodic cycle arithmetic; put `@budget(max_heap_allocs: 0)` on
  critical hot helpers.
- `schema_id`, `topic_id_of`, `check_topic_name`: schema/topic identity.

Background threads are exposed through a `RunningNode` handle; stop it with
`run.stop()` and release endpoints with `.release()` where the type is
linear (`Publisher`, `Subscriber`, `TensorPublisher`, `TensorSubscriber`,
`Node` before `start`). Stop the node before releasing subscribers.

## Limits (V1)

- No model hosting or inference runtime: V1 is transport-first AI awareness
  (tensors on their own lane). A custom model format is future work.
- No clock synchronization between hosts: staleness is computed from the
  sender's wall timestamp and the receiver's wall clock, so it is an
  estimate.
- No security: frames are checksummed for corruption, not authenticated or
  encrypted.
- Same-host tensor topics use an FFI-backed `/dev/shm` slot transport
  (`/dev/shm/flesh-<bulk_port>-<topic_id>.shm`), with TCP fallback for remote
  peers, stale files, or frames larger than 2 MiB. Control messages stay on
  UDP. Program code calling `Node.start` must `provide { flesh.FleshShm }`
  around it and depend on `flesh` with `allow_ffi: true` (the examples and
  benchmark workload show this).
- Linux only (x86-64/arm64).
- No receive-buffer pooling, subscription manifests, or 64-byte tensor
  alignment in V1.

## Links

- Design spec: `docs/superpowers/specs/2026-12-31-flesh-robotics-middleware-design.md`
- Implementation plan: `docs/superpowers/plans/2026-12-31-flesh-v1.md`
- User guide (nodes and custom messages): `docs/USER_GUIDE.md`
- Two-robot demo: `examples/two_robot/README.md`
- Talker/listener example: `examples/talker_listener/README.md`
- Minimal node example: `examples/minimal_node/`
- Acceptance benchmark and results: `bench/acceptance/README.md`,
  `bench/acceptance/RESULTS.md`
- Deployment notes: `docs/DEPLOYMENT.md`
- Transport notes (including the shared-memory evaluation): `docs/TRANSPORT.md`
