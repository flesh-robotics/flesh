# Flesh

Flesh is a Blood-native robotics middleware built around three ideas:

1. **AI-aware transport** — tensors are a first-class endpoint type with their
   own Bulk lane (TCP, or `/dev/shm` FFI slots on the same host), separate from
   control messages.
2. **Real-time inside each robot** — critical loops run on dedicated threads
   while bulk workers and inference sit beside them.
3. **Fast multi-robot communication** — peer-to-peer UDP control and TCP bulk
   frames, multicast discovery beacons, and static-peer fallback.

Flesh is standalone: robot programs are written in Blood against Flesh's
`Node` API, not bridged to ROS 2.

## Repositories

| Repository | Contents |
| --- | --- |
| `flesh-robotics/flesh` | Core middleware package (`flesh`) — this repo |
| `flesh-robotics/flesh-tools` | `msgc` compiler and the `flesh` CLI |
| `flesh-robotics/flesh-msgs` | Standard messages and services (`common_msgs`: `std_msgs`, `std_srvs`, `geometry_msgs`, `sensor_msgs`, `nav_msgs`) |
| `flesh-robotics/flesh-examples` | Example nodes and the ROS 2 acceptance benchmark |

## Core layout

```text
package.blood      core package `flesh` (caps: Clock, Env, Fs, Net, Scheduler)
src/
  core/            version, lanes, schema/topic ids, Tensor, packed messages
  wire/            52-byte FLSH header, CRC32, control/bulk frame codec
  runtime/         latest-value mailbox, staging, deadlines, periodic, stats
  transport/       UDP control, TCP bulk, FFI shared memory, discovery, Node
tests/             core/wire/runtime/transport tests
docs/
  ARCHITECTURE.md  module map, threading and transport design
  USER_GUIDE.md    nodes, messages, CLI workflow
  TRANSPORT.md     transport and FFI shared-memory notes
  DEPLOYMENT.md    Linux deployment and two-host notes
```

The package root is `src: "."` so `tests/` lives beside `src/` in the same
package.

## Toolchain

- Blood **0.0.28** (pinned, unmodified)
- Clang 16 or newer (`$BLOOD_CC` may point to it); the same-host shared-memory
  path uses the small C shim `src/transport/shm_ffi.c`
- Linux x86-64 or arm64

## Workspace underlays

A dependent workspace such as `flesh-examples` declares `Dep { name: "flesh", ... }`
without a `vendor/` copy. Check out this repository separately and load it in
each terminal before building or running the dependent workspace:

```sh
flesh workspace add /path/to/flesh
flesh build
```

Loaded workspaces act as source underlays for `flesh build`, `check`, `test`,
`run`, and `launch`; target packages win name collisions and underlay
checkouts are not modified. Direct `blood` commands do not use terminal
workspaces. See `docs/USER_GUIDE.md` for details.

## Check and test

From this repository:

```sh
blood check
blood test
```

CI runs both with Blood 0.0.28 on Linux (`.github/workflows/ci.yml`).

`flesh` CLI workflows (`flesh build`, `flesh run`, `flesh topic ...`) come
from the separate `flesh-tools` repository; examples live in
`flesh-examples`.

## API overview

- `flesh.Node.open(name)` opens a node from deployment defaults (`FLESH_*`
  environment variables) and avoids hard-coded addresses/ports.
- Typed parameters: `node.param_bool/u64/i64/f64/str(name, default)`,
  overridden by `FLESH_PARAMS` JSON from `flesh run --param` or YAML launch
  files (`flesh launch`); declared values are visible through `flesh param
  get/list/dump`, mutable with `flesh param set`, and observable with the
  started handle (`param_version`, `param_wait_change`, live getters) or
  `flesh param watch`.
- Request/reply services (`advertise_service` / `create_service_client`,
  `.srv`) and streaming actions (`advertise_action` / `create_action_client`,
  `.action` Goal/Result/Feedback with feedback and cancellation); live service
  and action counts/clients/latency are advertised in discovery metadata v6.
- Endpoints: `ns.advertise<M>(topic, lane)`, `ns.subscribe<M>(topic, lane)`,
  plus `advertise_tensor` / `subscribe_tensor` for Bulk data.
- `Lane.Critical` and `Lane.BestEffort` use the UDP control plane (payload
  ≤ 1024 bytes); tensors use `Lane.Bulk` (TCP / same-host shared memory,
  frames ≤ 16 MiB).
- Subscribers use `take()`/`take_envelope()`; tensor subscribers use
  `take_latest()`/`take_latest_envelope()`. `stats()` returns a
  `StatsSnapshot`.
- Messages are `.msg` definitions compiled into Blood structs with
  `bind.Pack` and a `flesh.Message` schema id.
- Same-host tensor topics use `/dev/shm/flesh-<bulk_port>-<topic_id>.shm`
  through FFI, with TCP fallback for remote peers, stale files, or large
  frames. Programs calling `Node.start` must `provide { flesh.FleshShm }` and
  depend on `flesh` with `allow_ffi: true`.

## Limits (V1)

- No model hosting/inference runtime; transport-first AI awareness only.
- No clock synchronization between hosts.
- No authentication or encryption (CRC32 only detects corruption).
- Linux only (x86-64/arm64).
- No subscription manifests, receive-buffer pooling, or 64-byte tensor
  alignment in V1.

## Links

- Architecture overview: `docs/ARCHITECTURE.md`
- User guide (nodes, messages, CLI): `docs/USER_GUIDE.md`
- Transport notes: `docs/TRANSPORT.md`
- Deployment notes: `docs/DEPLOYMENT.md`
- Tools: `flesh-robotics/flesh-tools`
- Examples and benchmark: `flesh-robotics/flesh-examples`
