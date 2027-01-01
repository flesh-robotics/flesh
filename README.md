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
examples/two_robot/              two-robot demo and runbook
examples/talker_listener/        minimal talker/listener pair (ROS 2 tutorial style)
examples/minimal_node/           minimal node using a generated .pulse message
tools/                           compiled Blood tools workspace (nested)
  flesh/                         Flesh CLI: build/check/test/run/list/pulse/topic
  pulsec/                        .pulse message compiler library
bench/acceptance/                Flesh workload (src/ + tests/), ROS 2 baseline,
                                 orchestrator, RESULTS.md
docs/superpowers/specs/          approved design spec
docs/superpowers/plans/          implementation plan
docs/DEPLOYMENT.md               Linux deployment, ports, two-host notes
```

The root `package.blood` sets `src: "."` so the top-level `tests/` directory
belongs to the `flesh` package beside `src/`; workspace members under
`examples/` and `bench/` have their own `package.blood` and stay separate
packages. `tools/` is its own nested workspace (Pulse + Flesh CLI) so the tools
compile before the Flesh packages.

## Toolchain

- Blood **0.0.28** (pinned, unmodified)
- Clang 16 or newer (`$BLOOD_CC` may point to it); Flesh builds a small C shim
  (`src/transport/shm_ffi.c`) for the same-host shared-memory tensor path
- Linux x86-64 or arm64

If Blood or Clang are installed under `~/.local/bin`, put them on `PATH`
first (`export PATH="$HOME/.local/bin:$PATH"`).

## Build system

There are no `CMakeLists.txt` or `package.xml` files. Blood replaces them with:

- `package.blood` per package: name, source root (`src`), `deps`,
  capabilities, optional C/FFI build inputs and an optional `entry`.
- `workspace.blood`: the list of workspace members.

Dependencies are declared in each package's `deps` — all examples and the
benchmark workload declare `Dep { name: "flesh", ... }`. Blood reads that
graph and builds/checks dependencies automatically, so there is no manual
compile order to maintain.

The colcon-like CLI is **`flesh`** (`tools/flesh`), with the **Pulse**
compiler (`tools/pulsec`) as its library dependency. Tools live in their own
`tools/` workspace, so they compile first, before any Flesh packages. Build and
install the CLI once (into `~/.local/bin`, which must be on `PATH`):

```sh
cd tools/flesh
blood build flesh.main -o ~/.local/bin/flesh   # builds pulsec + flesh CLI
cd ../..
```

Then `flesh` is available natively from any directory. It discovers packages
recursively from `package.blood`, orders them by `deps`, regenerates `.pulse`
messages into each package's `build/generated/`, and builds every executable
entry into `build/<entry>`.

Common commands from the repository root:

```sh
flesh build                             # like colcon build: all packages under .
flesh build examples/minimal_node       # only packages under a directory
flesh check                             # check all workspace members
flesh test                              # run all workspace tests
flesh run talker_listener.talker.main -- --count 5
flesh list                              # list all Flesh packages
flesh pulse list                        # list Pulse messages in packages
flesh pulse show minimal_node.DriveCmd  # show one Pulse definition + schema
flesh node list                         # active nodes (discovery beacons)
flesh node info talker                  # details for one active node
flesh topic list                        # active topics only
flesh topic info chatter                # details for one topic
```

`flesh build` (or `flesh build DIR`) builds:

| Entry | Output |
| --- | --- |
| `minimal_node.main` | `examples/minimal_node/build/minimal_node` |
| `talker_listener.listener.main` | `examples/talker_listener/build/listener` |
| `talker_listener.talker.main` | `examples/talker_listener/build/talker` |
| `two_robot.main` | `examples/two_robot/build/two_robot` |
| `bench_flesh.main` | `bench/acceptance/flesh_workload/build/bench_flesh` |

Topic tools mirror the ROS 2 CLI workflow:

```sh
flesh topic list
flesh topic pub chatter HelloMsg '{"seq": 1, "data": "hi"}' --count 1
flesh topic echo chatter --once
flesh topic hz chatter --count 5
flesh topic pub cmd two_robot.DriveCmd '{"seq": 1, "vx": 0.5, "omega": 0.1}' --lane critical
```

`pub` sends a Pulse message encoded as JSON (fields by name), infers the lane
from package sources or accepts `--lane critical|best-effort`, and discovers
nodes via UDP 7401 (or uses `FLESH_PEERS` / `--peer HOST:PORT`). `echo` and
`hz` advertise themselves via discovery beacons and print decoded messages /
rate. `topic list` and `node list` inspect live discovery traffic and only
show what is currently active. See `docs/USER_GUIDE.md` for details.

Shell completion is built in for bash, zsh and fish:

```sh
flesh completion bash > ~/.local/share/bash-completion/completions/flesh
flesh completion zsh  > ~/.zfunc/_flesh      # if ~/.zfunc is on your fpath
flesh completion fish > ~/.config/fish/completions/flesh.fish
```

The bash completion installed for this account completes commands and
subcommands, `run` entries, topics, Pulses, node names/ids, and common flags.
It is active in new shells; open a new terminal (or source the file) after
rebuilding.

## Quickstart

From the repository root:

```sh
flesh build                             # regenerate messages + build all packages
flesh check                             # check all workspace members
flesh test                              # run all workspace tests
```

`flesh` is the colcon-like Blood CLI: it scans the current directory
recursively for `package.blood` files, builds their dependency order,
regenerates every package's `.pulse` message code into that package's
`build/generated/` directory, and builds every `pub fn main` entry into
`build/<entry>`. Blood has no pre-build hook, so run it after editing `.pulse`
files or on a fresh checkout.

To try the basic talker/listener pair interactively (after building), run
`flesh run talker_listener.listener.main` in one terminal and
`flesh run talker_listener.talker.main` in another (see
`examples/talker_listener/README.md`). Both nodes derive distinct default
ids/ports from their names and find each other through UDP discovery on
port 7401; `FLESH_*` environment variables override ids, ports and peers.

Run the acceptance comparison on loopback (build the benchmark binary with
`flesh build` first, which produces
`bench/acceptance/flesh_workload/build/bench_flesh`):

```sh
(cd bench/acceptance && python3 run_acceptance.py --trials 1 --seconds 2)
```

`run_acceptance.py` writes `bench/acceptance/RESULTS.md` and exits 0 iff the
pass rules hold (a 1-trial/2 s run is a smoke test; use `--trials 30
--seconds 5` for the full report).

## V1 API overview

Messages are defined in `.pulse` files (ROS-2-style `type name` lines) and
compiled into Blood structs with a schema id by Pulse (`tools/pulsec`):

```blood
// messages/DriveCmd.pulse
u64 seq
f32 vx
f32 omega
```

`flesh build` runs Pulse for every package with a `messages/` directory and
writes the generated source to `<package>/build/generated/` (ignored by git)
before invoking `blood`. Pulse emits `@derive(bind.Pack, std.Eq, std.Show) pub struct DriveCmd
{ ... }` plus `impl flesh.Message for DriveCmd` carrying the FNV-1a schema id.
Node code then contains no addresses, ports or schema numbers:

```blood
pub fn main() -> u8 needs { std.sys.Stdio, std.sys.Env, std.sys.Net, std.sys.Threads, std.sys.Clock, std.sys.Poll, std.sys.Fs } {
    provide { flesh.FleshShm } {
        let node = flesh.Node.open("minimal_node")?      // transport config from FLESH_* env
        let cmd = node.advertise<DriveCmd>("cmd", flesh.Lane.Critical)?
        defer cmd.release()
        let camera = node.advertise_tensor("camera")?
        defer camera.release()
        let run = node.start()?
        defer run.stop()
        cmd.publish(DriveCmd { seq: 1, vx: 0.5f32, omega: 0.1f32 })?
        let frame = flesh.Tensor.zeros(flesh.DType.F32, [480, 640])?
        camera.publish(move frame)?
        0u8
    }
}
```

- `flesh.Node.open(name)` reads `FLESH_ROBOT_ID`, `FLESH_CONTROL_PORT`,
  `FLESH_BULK_PORT`, `FLESH_DISCOVERY_PORT`, `FLESH_PEERS` (all optional;
  defaults: hash of name, derived 2xxxx/3xxxx ports, discovery 7401, empty
  peers). The explicit `flesh.Node.new(NodeConfig { ... })` API and
  `advertise_with_schema`/`subscribe_with_schema` remain for advanced use.
- `Lane.Critical` / `Lane.BestEffort` use the UDP control plane (payload ≤
  1024 bytes); tensors use the `Bulk` plane (TCP / same-host shared memory,
  frames ≤ 16 MiB).
- Subscribers read with `take()`/`take_envelope()`; tensor subscribers with
  `take_latest()`/`take_latest_envelope()`. `stats()` returns a
  `StatsSnapshot`.
- Messages are plain Blood structs deriving `bind.Pack`; see
  `examples/minimal_node` and `examples/talker_listener`. Generated message
  code lives in `build/generated/` and is never committed; re-run
  `flesh build` after editing `.pulse` files.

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
- User guide (nodes and `.pulse` messages): `docs/USER_GUIDE.md`
- Two-robot demo: `examples/two_robot/README.md`
- Talker/listener example: `examples/talker_listener/README.md`
- Minimal node example: `examples/minimal_node/`
- Acceptance benchmark and results: `bench/acceptance/README.md`,
  `bench/acceptance/RESULTS.md`
- Deployment notes: `docs/DEPLOYMENT.md`
- Transport notes (including the shared-memory evaluation): `docs/TRANSPORT.md`
