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
separate metadata datagram (`FLMD`, version 2) on the same discovery port and
interval, multicast and unicast to learned beacon sources. It carries the
node name, robot id, a list of declared topics (flags for published and/or
subscribed, lane tag, topic id, schema id and topic name), and declared node
parameters (name, type tag and canonical value). Parameter entries are
bounded: at most 32 parameters per node, 64-byte names, 256-byte values, a
4096-byte parameter section and an 8192-byte total metadata packet; the getters
and `Node.start` fail rather than truncating or splitting metadata. All
discovery receive buffers are 8192 bytes.

Version 2 decoders accept version 1 metadata packets with an empty parameter
list. Version 1 decoders reject version 2 metadata as a bad version while the
legacy beacon layout remains unchanged, so they still see peers; there is no
dual emission. Malformed or unknown metadata is ignored. `BYE` beacons still
remove a stopped node immediately. The `flesh` CLI consumes this live
metadata for `node list/info`, `topic list/info`, `param get/list/dump` and
active completion candidates, including bulk/tensor topics, parameters and
nodes with custom `FLESH_ROBOT_ID` values.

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
