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
  Each peer frame still has a 100 ms connect timeout and a 500 ms write
  deadline (`BULK_WRITE_TIMEOUT_NS`); a stalled peer only loses its frame.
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

## Same-host shared memory: evaluated and deferred

A shared-memory bulk fast path was implemented and tested (48/48 tests,
including an explicit slot-file check):

- receiver-owned file `/dev/shm/flesh-<bulk_port>.shm` with a 40-byte header,
  four 2 MiB frame slots, a receiver heartbeat for staleness detection, and a
  read-only `SharedReadMap` in the bulk listener;
- sender-side `pwrite` of the complete FLSH bulk frame into a slot, then the
  slot version word published last; a 1-byte UDP doorbell on the peer's bulk
  port wakes the receiver, with a 50 ms poll-timeout scan as fallback;
- automatic TCP fallback when the file is missing/stale, the peer is remote,
  or the frame exceeds a slot.

It was not kept because it is slower than loopback TCP on Blood 0.0.28:

- the only safe bulk read from shared memory, `SharedReadMap.copy_out`, took
  4.9-6.3 ms per 1.2 MB tensor (and `Fs.write_at` on the tmpfs file ~1.5 ms),
  while the whole loopback TCP tensor path measured 0.5-1.3 ms p50;
- Blood 0.0.28 offers no zero-copy slice of a shared mapping and no byte
  write into a writable mapping (only scalar `SharedRwPin` stores), so a
  true zero-copy tensor handoff is not expressible without FFI;
- with the benchmark's 31 spinner workers, the extra receiver-side copy
  increased tensor p99 and critical misses instead of reducing them.

Revisit shared memory if Blood exposes a fast writable mapping view or a
zero-copy shared slice, or if an FFI-backed mapping is acceptable. Receive
buffer pooling is deferred for the same reason: `Tensor` owns its buffer and
there is no drop hook to return buffers to a pool.

Note: later benchmark attempts on this workstation ran while unrelated
desktop jobs (Blender, Godot) were consuming most CPUs; use a quiet host for
new comparative measurements.
