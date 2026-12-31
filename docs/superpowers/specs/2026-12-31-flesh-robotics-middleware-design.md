# Flesh — a Blood-native robotics middleware: design

Working name: **Flesh** (taken from the project folder; the partner has not named it).
Status: draft for builder check.

## Intent and why

Robotics teams write robot software in Blood against a new middleware that is a
step beyond ROS 2. The project targets three weaknesses the partner named in
ROS 2: it is not aware of AI workloads, its real-time behaviour is soft when a
node has several callbacks, and its DDS-based communication is heavy on the wire.

The setting is multi-robot systems running AI models, connected over Ethernet
or WiFi. The middleware must be:

- **AI-aware**: tensors are first-class data, and AI work is isolated from
  control work.
- **Real-time inside each robot**: critical work (control loops) holds its
  deadline no matter what else runs in the same process, including inference.
- **Good communication between robots**: fast and predictable over Ethernet and
  WiFi, with defined and observable behaviour under load. The wireless hop is
  not promised a hard guarantee; the guarantee lives inside the robot.
- **Better than ROS 2** on performance, resource cost, and communication
  performance and speed.

New robot code is written in Blood against this middleware; it is not a ROS 2
bridge or a drop-in replacement.

## Goals for the first version (V1)

V1 is a thin vertical slice that proves the three claims end to end on two
robots. It contains:

1. **Tensor** as a native data type: dtype, shape, aligned buffer, views for
   borrowing, move-of-ownership for handoff without copying.
2. **Typed topics**: a user-defined message struct carries data on a named topic;
   messages are encoded in a fixed binary wire format, with schema identity
   checked on receipt.
3. **A criticality-aware runtime** with three classes of work: `Critical`
   (periodic, deadline), `Bulk` (tensors and large data), `BestEffort`
   (telemetry and inference-like work). Critical callbacks run on dedicated
   OS threads and are never blocked by non-critical work or by the network.
4. **A two-plane wire protocol**: a control plane (small UDP datagrams, newest
   wins, no retransmit, staleness and gap detection) and a bulk plane (reliable
   stream for large tensors, latest-wins, bounded memory, pooled receive
   buffers). Both run over ordinary Ethernet/WiFi without special hardware.
5. **Multi-robot pub/sub**, peer-to-peer with no broker: local discovery by
   multicast plus static peer lists for networks where multicast is blocked.
6. **Deadline and link observability**: deadline-miss counters, latency, jitter,
   drops and staleness per topic.
7. **A benchmark and demo**: a two-host scenario with a critical loop, a fake
   inference workload and a tensor stream, run over loopback, Ethernet and
   WiFi, with the same scenario written for ROS 2 on the same machines where
   ROS 2 is available.

### Success yardstick and acceptance

The partner did not pick one; this is the lead's proposal, open to change.

Two robots linked over WiFi, each running a critical loop beside an AI model:

- zero critical deadline misses under best-effort load (repeated runs);
- p99 and worst-case latency and jitter for critical messages;
- CPU and memory cost per node;
- wall time and throughput to move a large tensor across the link;
- the same numbers for an equivalent ROS 2 stack on the same hardware.

Acceptance envelope for "zero misses": a machine with at least one core of
headroom beyond the critical threads' needs; critical loops using at most 50%
of a core in total; the worker pool saturated with one CPU spinner per worker
thread plus a blocking fake-inference workload. Runs are unprivileged. Pinning
critical threads or raising their scheduling priority is optional deployment
hardening, not required to pass; misses under deliberate overload are measured
and reported, not hidden.

ROS 2 baseline: ROS 2 Jazzy LTS (the installed distribution), default RMW and
default QoS, one equivalent single-threaded-executor node and one
multi-threaded-executor variant (the callback-contention case), same scenario,
hardware and harness, 30 trials, reporting p50/p99/worst-case. V1 passes when
zero misses hold inside the envelope above and Flesh is strictly better than
the ROS 2 baseline on critical-message worst-case jitter and tensor transfer
wall time; other metrics are reported side by side. These thresholds are the
lead's call and the partner may change them.

## Non-goals for V1

- Hosting or running AI models: no inference engine, no GPU memory management.
  The middleware schedules inference-class work and carries tensors; a node
  implements a thin model-runner boundary over FFI (ONNX Runtime, TensorRT, or
  similar) when it wants to.
- ROS 2 interop, DDS, or a migration bridge.
- Hardware drivers, sensor abstraction, kinematics, simulation physics.
- Services, actions, parameter servers, launch files: ROS parity is not a goal.
- TLS, authentication, or any security model.
- Windows, macOS, RTOS, microcontrollers. Linux (x86-64, arm64) only.
- Shared-memory transport for same-host processes. Worth doing later; V1 uses
  loopback sockets and documents this honestly.
- Clock synchronisation between robots.
- A math/tensor-ops library. Tensor is a data type with metadata and
  serialisation, not NumPy.

## Anti-goals

Things that would make this a failure even if it compiles and runs:

- Promising hard real-time across WiFi. The design must state clearly what is
  guaranteed where.
- A general-purpose executor that lets a slow callback stall a critical one —
  the ROS 2 failure the partner named.
- Copying large tensors through intermediate buffers "for convenience".
- Letting encoding/decoding allocate on the critical path in steady state.
- Claiming zero-copy where the kernel still copies; the claim must be exact.
- Depending on unstable corners of a pre-alpha compiler where a plain design
  would do.

## Constraints and facts

About Blood (checked 2026-12-31, docs and repository `anomalyco/blood`):

- Pre-alpha (documentation says v0.0.28; no backward compatibility before 1.0;
  known gaps in the ownership checker). Compiler and standard library are a
  moving target. Pin one version for the whole V1 and record it.
- Native targets: Linux x86-64-v3 and arm64 (needs Clang 16+). No RTOS target
  found.
- Useful existing pieces: `std.sys.Net` (IPv4/IPv6 TCP and UDP sockets,
  multicast join, non-blocking modes, vectored send), `std.sys.Threads`
  (dedicated joinable OS threads), `std.tasks` (structured scopes, fork/all/
  race/timeouts, worker pool), `std.sync` (atomics, channels, mutexes,
  barriers, `Shared`), `std.time`, `std.sim` (`SimHost`, virtual clock,
  `SimNet`, network partition/heal), typed `needs`/`fails` effects, refinement
  types and `@budget(max_heap_allocs: 0)` for tests, `std.sys.SockKind`
  datagram/stream. Packages exist for BLAS, QUIC, gRPC, tensor-adjacent math,
  but V1 should not depend on them for the core.
- Missing: tensors as a type, any messaging layer, explicit thread priority
  and affinity in the public API (FFI to `pthread_setschedparam` and
  `sched_setaffinity` is possible if needed; off by default).
- **Blood stays unmodified.** Flesh builds against one pinned Blood release,
  no compiler or standard-library patches. Tensor, message derive, schema
  hashing, scheduling and transport are plain Blood and FFI using what the
  release provides; both robots use the same toolchain.

Platform assumptions:

- Linux robots; each middleware process is one Blood executable, and in V1
  one process is one node and one peer. Several logical nodes in one process
  are deferred; this keeps topic, callback, FFI-model and cost accounting
  unambiguous.
- "Real-time inside a robot" means structural isolation, dedicated threads,
  no allocation on the critical path, and measured deadline misses. It is not
  a certified hard-real-time claim. Deployment notes may recommend a PREEMPT_RT
  kernel, pinned cores and `CAP_SYS_NICE`, but the tests must pass without
  special privileges.
- WiFi cannot guarantee deadlines; "good communication" means prioritised,
  bounded, observable delivery with explicit staleness, not a hard guarantee.

## Shape of the system

A Blood workspace in this repository with the middleware as a library linked
into each robot process. Peer-to-peer; no broker, no daemon.

### Data model

- `Tensor`: dtype (V1: `f32`, `f16`, `bf16`, `i8`, `u8`, `i32`, `i64`, `bool`),
  rank up to 4, contiguous row-major, owning byte buffer (runtime allocator
  alignment in V1; explicit 64-byte alignment is deferred with SIMD work),
  plus a view form for borrowing. Constructors take ownership of an existing buffer without
  copying. Receive buffers are allocated aligned off the critical path and
  moved into the `Tensor` without a further copy; pooling them is deferred
  past V1.
- Messages: user structs deriving the middleware's message serialisation
  (Blood's `@derive(bind.Pack)` in V1). Fields may include tensors. Wire
  format is fixed, little-endian, typed; no self-describing format. A 64-bit
  schema id, derived by the middleware's `schema_id(canonical)` function from
  a versioned schema string declared with the message type, travels with each
  frame; a receiver rejects mismatches. Generating the id from compiler
  reflection is deferred past V1.
- Topic: a name and a message type, created through the runtime. Publishing and
  subscribing are typed.

### Criticality model and runtime

Three classes, declared statically with the API:

- `Critical { period, deadline }`: small bounded payloads (cap around 1 KiB),
  newest-wins, no retransmit. Runs on a dedicated OS thread per critical group.
- `Bulk`: tensors and large payloads, reliable stream, latest-wins per topic,
  bounded staging, drop-oldest.
- `BestEffort`: telemetry, logs, inference-like work; may drop.

Criticality belongs to the endpoint, not to the message type or tensor: a
publisher and a subscriber each declare the class when the endpoint is created.
Both ends of a topic must declare the same class; a mismatch is reported as a
configuration error, not silently downgraded. Transport mapping is fixed for
V1:

- `Critical` and `BestEffort` both travel on the control UDP plane. The ~1 KiB
  datagram cap applies to both; payloads that do not fit must be sent as
  `Bulk` (there is no large best-effort lane in V1).
- `Bulk` travels on the bulk TCP plane only.

Runtime lanes:

- Critical callbacks each get a dedicated OS thread (`std.sys.Threads`), never
  shared with other classes. Same-class callbacks that must not block each
  other get separate groups; grouping is explicit.
- Non-critical work (best-effort decoding, bulk I/O, inference-class tasks)
  runs on worker threads or `std.tasks`.
- Cross-lane handoff uses bounded channels or a latest-value slot with an
  atomic swap. Critical code never takes a lock held by non-critical code,
  never waits on the network, and does not allocate in steady state. Tests
  enforce no-allocation with the compiler's heap budget.
- Inbound demultiplexing: a dedicated network thread per plane. The control
  plane reads critical datagrams into preallocated per-topic slots; the bulk
  plane owns reads/decodes off the critical path.
- Deadline accounting uses the monotonic clock around callbacks; misses and
  overruns are counted and exposed.

This deliberately removes the "one executor, many callbacks" model the partner
named as the ROS 2 problem.

### Wire protocol (V1)

- **Control plane**: UDP, one datagram per message, frame capped to fit a
  typical 1500-byte path MTU (payload cap ~1 KiB). Header carries protocol
  version, kind, sender identity, topic id, schema hash, sequence number, send
  timestamp, priority/lane hint, payload length and checksum. Datagrams are
  demultiplexed by topic; drops are acceptable and visible as sequence gaps.
- **Bulk plane**: TCP stream per peer, framed messages, multiplexing multiple
  bulk topics. Receiver reads directly into an aligned buffer and hands
  ownership up without another copy; frame size is capped (configurable) to
  bound memory. Sending uses vectored writes where available.
- **Bulk latest-wins has two distinct, named effects.** Sender: a bounded
  per-topic staging queue drops the oldest unsent frame when full (counter:
  sender-dropped). Receiver: one slot per topic; a newly completed frame
  replaces an unread older frame (counter: receiver-superseded). The TCP
  stream itself skips no frames: a partially received frame is always read to
  completion and decoded to keep framing, then offered to the slot. Sequence
  gaps exist only on the UDP plane; TCP loss shows as latency, not gaps.
- **No copying above the kernel**: the design states per path where copies
  happen. Placement of topic hashing, checksums, and pacing is the builder's
  call but must not add copies on the critical send or receive path.
- **Time**: monotonic clock for all local deadlines. Header timestamps are
  wall-clock nanoseconds for estimating age; V1 assumes rough clock alignment
  and treats age as an estimate. Staleness is local-receive-time based.
- **Congestion**: bulk traffic is paced on its own thread; critical sends are
  non-blocking from the critical thread. Bulk queuing never delays control
  datagrams at the middleware level.

### Discovery and multi-robot

- A robot process has a configured `robot_id`, participant identity, and
  listen ports. Discovery is peer-to-peer on the local network: a periodic
  multicast beacon; a heartbeat expiry removes dead peers. In V1 a publisher
  sends its topics to every live peer and receivers filter by topic, schema and
  lane; per-topic subscription manifests are deferred. Static peer address
  lists are supported and take precedence on networks where multicast is
  blocked.
- Everything within a domain is addressed by topic; per-robot namespacing is a
  naming convention, not a broker feature. Identical compilers on both sides
  give identical schema hashes.
- Peer loss and network partition must surface as staleness/peer-down state;
  no silent stalls.

### Observability and benchmark

- Per-topic counters: sent, received, dropped, sequence gaps, staleness, round
  and callback latency histograms or percentiles, deadline misses.
- A benchmark harness runs the same two-host scenario for Flesh and, where
  installed, an equivalent ROS 2 stack: critical loop at a fixed rate, a fake
  inference workload on the worker pool, a tensor stream (e.g. camera-sized
  f32 tensors), over loopback, Ethernet and WiFi, with `tc netem` optional for
  loss/jitter.
- A demo: two robot processes exchanging critical commands and tensor frames,
  runnable on one machine first, then two.

## Future directions beyond V1

- A Flesh-native model format/type alongside `.pt`, safetensors, ONNX and
  GGUF: a tensor-and-metadata container the middleware understands natively
  (zero-copy tensor views, model identity checked like a schema). Not in V1;
  the V1 model-runner boundary keeps room for it.
- Tensor receive-buffer pooling, shared-memory transport for same-host
  processes, per-topic subscription manifests, and schema ids generated from
  compiler reflection.

## Decisions and calls

Chosen by the partner:

- Middleware grounded in Blood; new robot code written in Blood against it.
- AI-aware, real-time with critical parts, fast communication over Ethernet
  and WiFi, multi-robot, better than ROS 2.
- Critical deadlines are guaranteed inside each robot; the WiFi hop keeps good
  communication without an impossible hard guarantee.
- Transport-first AI awareness was accepted as the direction; model hosting is
  not in the first version.

Lead's calls (check these while reading):

- Name "Flesh" as a working name.
- V1 scope as a thin vertical slice: tensor, typed topics, three classes, two
  transport planes, discovery, observability, benchmark.
- Non-goals list above, especially no model hosting, no shared memory, no
  security, Linux only.
- Three classes instead of a finer priority scheme; class on endpoints, not
  messages; Critical and BestEffort on UDP, Bulk on TCP.
- Unmodified pinned Blood release; no compiler or standard-library work.
- One process = one node = one peer in V1.
- Bulk latest-wins split into sender drop-oldest and receiver replace-unread;
  partial frames always completed.
- Acceptance envelope and ROS 2 baseline definition as stated above.
- UDP control plane and TCP bulk plane; no QUIC in V1.
- Peer-to-peer with multicast discovery plus static peers; no broker.
- No clock sync in V1; staleness is estimated.
- Pin a Blood version; normal kernel with optional hardening, not a hard-RT
  platform claim.
- Success yardstick as proposed.

## Testing and verification

- Deterministic unit tests with synthetic timestamps for encoding, sequence
  gaps, staleness, peer expiry and deadline counters; loopback socket tests for
  the send/receive paths. No `SimNet`/virtual-network simulations in V1.
- Stress tests: critical loop beside a CPU hog and a blocking fake-inference
  workload; repeated runs must show zero deadline misses. No-allocation budget
  tests on hot encode/decode/send/receive paths.
- Integration tests on loopback sockets within one host, then a two-host
  harness; benchmark report with the yardstick.
- Every slice lands with tests before the next depends on it.

## Risks

- Blood is pre-alpha: compiler and library changes, possible bugs. Mitigation:
  pin a version, keep protocol and data model in plain Blood, isolate FFI
  behind narrow edges, verify toolchain availability before planning the
  install step.
- Thread priority/affinity may need FFI; the isolation claim must hold with
  plain threads if privileges are absent.
- WiFi variability makes benchmark results noisy; run multiple trials and
  record conditions.
- ROS 2 may not be installed where the benchmark runs; the report must say
  what was measured and what was only specified.
- Encoding and zero-copy claims need careful per-path accounting.

## Left to the builder

- Byte-level wire layout, topic ids and schema hashing, checksum choice,
  frame and discovery message formats.
- Rust/Blood-idiomatic API names, derive mechanism and module/package layout.
- Buffer pool design, allocator strategy, latest-value slot implementation.
- Concrete thread placement, optional priority/affinity hardening, and how
  callback groups are declared.
- Benchmark harness implementation and ROS 2 comparison program details.
- Milestone slicing into implementation tasks.
