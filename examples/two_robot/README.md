# Two-robot demo

`robot-a` simulates a publisher robot: a dedicated 100 Hz thread publishes a
`DriveCmd` on the Critical topic `cmd` and a 160x120 F32 tensor on the Bulk topic
`camera` every 100 ms. `robot-b` subscribes to both topics: a 100 Hz critical
thread takes `cmd` messages and records deadline misses with `DeadlineTracker`,
while a separate non-critical worker takes the newest camera tensor, burns 5 ms
of busy work as fake inference, and never runs on the critical thread.

## Local loopback smoke test

From the repository root:

```sh
./examples/two_robot/run_local.sh
```

The script builds `two_robot.main`, runs `robot-b` for 4 seconds, starts
`robot-a` half a second later with `--peer 127.0.0.1` for 3 seconds, and checks
the `stats`/`result` lines. It prints `demo OK` on success. The stats lines look
like:

```
stats role=a topic=cmd sent=300
stats role=a topic=camera sent=30 dropped=0
stats role=b topic=cmd received=300 superseded=0 gaps=0 misses=0
stats role=b topic=camera received=30 superseded=0
result misses=0 received=300
```

## Two-host procedure

Build the binary with `blood build two_robot.main -o .build/two_robot` (from
`examples/two_robot`), then copy it to both robots.

On robot B:

```sh
<bin> robot-b --seconds 30 --discovery-port 7401
```

On robot A:

```sh
<bin> robot-a --seconds 30 --peer <B-IP> --discovery-port 7401
```

Default ports are A `--control-port 17460 --bulk-port 17463`, B
`--control-port 17461 --bulk-port 17462`. Open these ports in the host/network
firewall:

| Purpose | Protocol | Ports |
| --- | --- | --- |
| Control plane (cmd) | UDP | 17460 (A), 17461 (B) |
| Bulk plane (camera tensors) | TCP | 17462 (B), 17463 (A) |
| Discovery beacons | UDP | 7401 (multicast group 239.255.77.77) |

### Static-peer fallback and fixed pairing

`--peer HOST` adds one static peer using a fixed port pairing rule:

- A assumes B is at `control_port + 1`, `bulk_port - 1`, and `robot_id 2`.
- B assumes A is at `control_port - 1`, `bulk_port + 1`, and `robot_id 1`.

With the defaults this maps A to B on UDP 17461 / TCP 17462 and B to A on UDP
17460 / TCP 17463. Discovery uses UDP multicast on port 7401 (beacons every
second, peers expire after 3 seconds). If multicast is blocked on a WiFi or
switched network, keep the `--peer <B-IP>` static-peer fallback on A: publishers
send to the union of static and live discovered peers, so the demo still works
without multicast.

### CLI

```
two_robot <robot-a|robot-b> [--peer HOST] [--control-port N] [--bulk-port N]
          [--discovery-port N] [--seconds N]
```

`--discovery-port 0` (the default) disables discovery. `--seconds` defaults to
10.
