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
| Critical received | 484 | 243 | 148 |
| Critical cycles | 600 | 414 | 397 |
| Critical misses | 3 | 348 | 370 |
| Critical jitter ns | 4262358 | 208061401 | 226609785 |
| Critical max gap ns | 33800474 | 231990356 | 200344138 |
| Critical p50 ns | 652145 | 6919629 | 6807280 |
| Critical p99 ns | 1598235 | 246536424 | 313871302 |
| Critical worst ns | 4630010 | 293556947 | 342213007 |
| Tensor received | 50 | 46 | 36 |
| Tensor bytes | 61440000 | 56524800 | 44236800 |
| Tensor p50 ns | 4337751 | 61895165 | 71110417 |
| Tensor p99 ns | 42942130 | 269423346 | 240227133 |
| Tensor worst ns | 42942130 | 269423346 | 240227133 |
| Inference processed | 50 | 46 | 36 |
| Sender critical sent | 500 | 359 | 361 |
| Sender tensor sent | 50 | 49 | 50 |
| Sender CPU ms | 540.0 | 4530.0 | 3430.0 |
| Receiver CPU ms | 213270.0 | 6280.0 | 6950.0 |
| Sender peak RSS MiB | 3.6 | 78.9 | 115.2 |
| Receiver peak RSS MiB | 4.0 | 80.4 | 84.1 |
| Receiver wall s | 7.0 | 7.8 | 8.2 |

## Pass rules

- FAIL [1] Flesh critical misses == 0 in every trial (max misses 41)
- PASS [2] median Flesh critical jitter 4262358 ns < ROS 2 single 208061401 ns and < ROS 2 multi 226609785 ns
- PASS [3] median Flesh tensor p99 42942130 ns < ROS 2 single 269423346 ns and < ROS 2 multi 240227133 ns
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

The 30-trial run was executed on a shared desktop session (window manager, browser, and the
agent harness itself active), so the receiver had 31 spinner workers on 32 logical CPUs while
other processes also used CPU. Rule 1 (zero Flesh misses in every trial) failed here with a
median of 3 misses out of 600 critical cycles per trial (max 41); a standalone 31-spinner probe
on the same machine shows the same occasional multi-millisecond OS wakeup delays for a plain
sleeping 100 Hz thread, independent of Flesh. Rules 2-4 passed. Re-run
`python3 run_acceptance.py --trials 30 --seconds 5` on a quiet host to confirm rule 1 under a
true one-core headroom envelope.
