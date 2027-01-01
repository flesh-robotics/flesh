# Flesh acceptance results

- Date: 2027-01-01
- Trials: 30, run length: 5 s per node (receiver runs 6 s), receiver `--hogs 31`
- Machine: 13th Gen Intel(R) Core(TM) i9-13980HX, 32 logical CPUs, loopback (`127.0.0.1`)
- Blood: `blood 0.0.28 (#de7e0ab5, store vintage #b6a0044a)`
- ROS 2: `Jazzy (ros-jazzy-rclpy 7.1.12-1noble.20260912.162354, ros-jazzy-ros-base 0.11.0-1noble.20261006.035407)`
- Workload: critical topic `bench_cmd` (256-byte pad, 100 Hz, 5 ms deadline) and tensor topic `bench_frame` (640x480 F32, 10 Hz, 5 ms fake inference)

## Median values per stack and variant

| Metric | Flesh | ROS 2 single | ROS 2 multi |
| --- | ---: | ---: | ---: |
| Critical received | 446 | 214 | 129 |
| Critical cycles | 600 | 440 | 391 |
| Critical misses | 5 | 401 | 368 |
| Critical jitter ns | 4304059 | 234180821 | 306122553 |
| Critical max gap ns | 89508227 | 241946631 | 326322809 |
| Critical p50 ns | 629006 | 7705260 | 7011205 |
| Critical p99 ns | 2394958 | 227132715 | 363846475 |
| Critical worst ns | 5181293 | 288665733 | 384613068 |
| Tensor received | 50 | 41 | 28 |
| Tensor bytes | 61440000 | 50380800 | 34406400 |
| Tensor p50 ns | 3528315 | 56318006 | 68149509 |
| Tensor p99 ns | 51309536 | 257367556 | 365235303 |
| Tensor worst ns | 51309536 | 257367556 | 365235303 |
| Inference processed | 48 | 41 | 28 |
| Sender critical sent | 500 | 346 | 347 |
| Sender tensor sent | 50 | 47 | 47 |
| Sender CPU ms | 510.0 | 3340.0 | 3360.0 |
| Receiver CPU ms | 205130.0 | 6180.0 | 6680.0 |
| Sender peak RSS MiB | 3.6 | 78.9 | 112.7 |
| Receiver peak RSS MiB | 5.2 | 80.4 | 84.4 |
| Receiver wall s | 7.0 | 8.1 | 8.3 |

## Pass rules

- FAIL [1] Flesh critical misses == 0 in every trial (max misses 97)
- PASS [2] median Flesh critical jitter 4304059 ns < ROS 2 single 234180821 ns and < ROS 2 multi 306122553 ns
- PASS [3] median Flesh tensor p99 51309536 ns < ROS 2 single 257367556 ns and < ROS 2 multi 365235303 ns
- PASS [4] Flesh critical received > 0 and tensor received > 0 in every trial

Overall: **FAIL**

## Notes

- Pass rule 1: Flesh critical misses == 0 in every trial.
- Pass rule 2: median Flesh `critical.jitter_ns` is lower than the median for both ROS 2 single-executor and multi-executor runs.
- Pass rule 3: median Flesh `tensor.p99_ns` is lower than the median tensor p99 for both ROS 2 executor variants.
- Pass rule 4: every Flesh trial has `critical.received > 0` and `tensor.received > 0`.
- CPU ms and peak RSS MiB are median per-trial `/proc` samples of each node side and have no pass rule.
- Two-host Ethernet/WiFi runs are not part of the automated pass rule; use the commands in `bench/acceptance/README.md`.

## Environment note

This is a second full 30-trial run on the same machine after the desktop load had dropped
(1-minute load average below 1). Rules 2-4 passed again; rule 1 still failed with a median of
5 misses per 600 critical cycles (max 97, 7/30 trials clean). A standalone probe on this host
with 31 spinner threads and no Flesh code also misses 10 ms/5 ms deadlines (1-20 misses per 600
cycles), and adding three 1 ms polling threads raises that to 17-93 misses with worst delays up
to 344 ms. The Flesh receiver's transport threads poll every 1 ms when idle; removing those
wakeups is the next transport improvement. Two-host Ethernet/WiFi and `tc netem` runs could not
be executed in this environment (single host, no root/CAP_NET_ADMIN, no second machine); the
commands remain in bench/acceptance/README.md.
