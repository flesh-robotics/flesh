# Flesh deployment notes

Flesh targets Linux hosts (x86-64 or arm64). This page covers ports,
two-host setup, and optional hardening. Flesh does not claim hard
real-time guarantees; its critical work runs on dedicated threads and the
acceptance benchmark measures how well deadlines hold under saturated
workers.

## Linux notes and optional hardening

- Any recent Linux kernel works. A PREEMPT_RT kernel is optional hardening,
  not required.
- Giving the process `CAP_SYS_NICE` or a `nice`/rtprio policy for critical
  threads, and pinning critical threads to dedicated cores, are optional
  hardening steps for deployments that need tighter tails.
- The critical thread should stay free of allocation and network calls:
  keep message takes and deadline accounting on it, and leave publishing
  and inference to other threads (as in the `flesh-examples` `two_robot` demo).
- Bulk egress uses one writer thread per node. It keeps one TCP connection
  per peer and reconnects after a failure instead of connecting per frame.
  Each peer frame is bounded by a 100 ms connect timeout (when connecting)
  and a 2 s idle write timeout (`BULK_WRITE_TIMEOUT_NS`) that resets while
  bytes make progress; a peer that stops reading loses its frame and can
  delay other bulk frames by at most that deadline, never a critical publish
  or take.
- Transport threads wait on socket readiness (UDP control and TCP listener)
  or on a publish wakeup (bulk writers) instead of polling; idle nodes wake
  only for their poll timeout (20-50 ms) and stop within that delay.
- Same-host tensor topics use `/dev/shm/flesh-<bulk_port>-<topic_id>.shm`
  shared-memory slot files (about 8 MiB per subscribed topic, removed on a
  clean stop; stale files are reused/overwritten and ignored by senders when
  the heartbeat is old). The receiver binds UDP on the same port number as
  its TCP bulk port for shared-memory doorbells. Remote peers, missing/stale
  files, or frames over 2 MiB use TCP. This path needs a C compiler (the
  package builds `src/transport/shm_ffi.c`) and programs that call
  `Node.start` must depend on `flesh` with `allow_ffi: true` and wrap the
  call in `provide { flesh.FleshShm } { ... }`.

## Firewall / port table

| Program | Role | Control (UDP) | Bulk (TCP) | Discovery (UDP) |
| --- | --- | ---: | ---: | ---: |
| `two_robot` demo | robot-a | 17460 | 17463 | 7401 (optional) |
| `two_robot` demo | robot-b | 17461 | 17462 | 7401 (optional) |
| `talker_listener` example | talker | 17464 | 17466 | 7401 (optional) |
| `talker_listener` example | listener | 17465 | 17467 | 7401 (optional) |
| `bench_flesh` | sender (robot 1) | 17500 | 17503 | - |
| `bench_flesh` | receiver (robot 2) | 17501 | 17502 | - |

Open inbound UDP on each node's control port (and discovery port 7401 when
discovery is enabled) and inbound TCP on each node's bulk port. Discovery
beacons are sent to the multicast group `239.255.77.77` on UDP 7401; nodes
also unicast beacons to beacon sources they have already heard from, which
helps on networks that block multicast.

Fixed peer pairing rule (used by both `two_robot --peer` and `bench_flesh
--peer`):

- the sender / robot A assumes the peer is at `control_port + 1`,
  `bulk_port - 1` (robot id 2)
- the receiver / robot B assumes the peer is at `control_port - 1`,
  `bulk_port + 1` (robot id 1)

## Two-host static-peer commands

Two-robot demo, on robot B:

```sh
<bin> robot-b --seconds 30 --discovery-port 7401
```

On robot A (static peer fallback, works even when multicast is blocked):

```sh
<bin> robot-a --seconds 30 --peer <B-IP> --discovery-port 7401
```

Benchmark workload, on host B (receiver):

```sh
./flesh_workload/build/bench_flesh receiver \
    --peer <A-IP> --control-port 17501 --bulk-port 17502 \
    --seconds 30 --json rx.json --hogs "$(nproc)"
```

On host A (sender):

```sh
./flesh_workload/build/bench_flesh sender \
    --peer <B-IP> --control-port 17500 --bulk-port 17503 \
    --seconds 30 --json tx.json
```

ROS 2 baseline comparisons over two hosts use the same `ROS_DOMAIN_ID` on
both machines; see the `flesh-examples` `bench/acceptance/README.md`.

## Discovery troubleshooting

- Discovery is enabled per node with a non-zero `discovery_port` (for
  example `--discovery-port 7401`); `--discovery-port 0` disables it.
- Beacons and node metadata (name, declared topics and parameters) are sent
  every second; a discovered peer expires after 3 seconds of silence
  (`PEER_EXPIRY_NS`).
  Stopping a node sends a `BYE` beacon so peers remove it immediately instead
  of waiting for expiry.
- Some WiFi access points and switched networks drop multicast
  (`239.255.77.77`). If discovery does not find the peer, pass the other
  robot's host explicitly with `--peer <IP>`. Static peers never expire and
  publishers send to the union of static and live discovered peers.
- Nodes ignore their own `robot_id` beacons; give each robot a distinct
  `robot_id` (the demo uses 1 for A and 2 for B).

## Clocks and staleness

There is no clock synchronization between hosts. Each frame carries the
sender's wall-clock timestamp, and receivers compute staleness against
their own wall clock, so `max_staleness_ns` and envelope latency are
estimates and include any clock offset between the two robots. Critical
periodic scheduling uses only the local monotonic clock. For a
cross-host latency budget, synchronize clocks externally (for example with
PTP or chrony) and account for the remaining offset.
