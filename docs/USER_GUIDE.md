# Using Flesh: nodes and custom messages

This guide shows the minimum a Blood program needs to create a Flesh node and
send/receive a custom message. Two complete, runnable examples live in the
repo:

- `examples/minimal_node/` — a single publisher program with a custom
  `DriveCmd` message (`src/messages.blood` + `src/main.blood`).
- `examples/talker_listener/` — a publisher and a subscriber for a custom
  `HelloMsg` (`src/chatter.blood`, `src/talker.blood`, `src/listener.blood`).

## 1. Package setup

A program that uses Flesh is a workspace member (or its own package) with a
`package.blood` like:

```blood
Package {
    name: "minimal_node"
    src: "src"
    deps: [Dep { name: "flesh", caps: [.Clock, .Fs, .Net, .Scheduler], allow_ffi: true }]
}
```

- `caps` must cover the capabilities `flesh` declares (`.Clock`, `.Fs`,
  `.Net`, `.Scheduler`).
- `allow_ffi: true` lets the program provide `flesh.FleshShm`, the small C
  shim Flesh uses for same-host shared-memory tensor transport. Programs that
  call `Node.start` wrap startup in `provide { flesh.FleshShm } { ... }` (see
  the skeleton below).
- Register the package in the workspace `workspace.blood` members list and
  run `blood check` from the repo root.

## 2. Define a custom message

A custom message is any Blood struct that derives `bind.Pack`. Put it in its
own file when both a publisher and a subscriber need it:

```blood
// examples/minimal_node/src/messages.blood
namespace minimal_node

@derive(bind.Pack, std.Eq, std.Copy, std.Show)
pub struct DriveCmd {
    pub seq: u64,
    pub vx: f32,
    pub omega: f32,
}

/// Bump the version suffix whenever the struct layout changes.
pub const DRIVE_SCHEMA: str = "minimal_node.DriveCmd.v1";

pub fn drive_schema_id() -> u64 {
    flesh.schema_id(DRIVE_SCHEMA)
}
```

Rules and useful facts:

- **Fields:** `bind.Pack` is implemented for `u8/u16/u32/u64`, `i8/i16/i32/i64`,
  `f32/f64`, `bool`, `str`, `Vec<T>`, `Option<T>`, tuples, and other
  `bind.Pack` structs. Fields are packed in declaration order.
- **Derives:** `std.Eq`/`std.Show` are handy for tests and printing; add
  `std.Copy` only when every field is copyable (a struct with `str` or `Vec`
  fields is not copyable).
- **Schema identity:** Blood has no reflection in Flesh V1, so the schema id
  is a 64-bit FNV-1a hash of a canonical string (`flesh.schema_id("...")`).
  Both sides must pass the same value to `advertise`/`subscribe`. A mismatch
  is rejected locally (`TopicError.SchemaMismatch`) and by receivers
  (counted as `rejected`). Bump the version string (`.v1` → `.v2`) whenever
  the layout changes.
- **Size limits:** the `Critical` and `BestEffort` lanes carry UDP datagrams
  with payloads up to 1024 bytes (`MAX_CONTROL_PAYLOAD`). Larger data belongs
  on a tensor topic (`Bulk`, up to 16 MiB frames), which is raw bytes and
  avoids the Pack copy.
- **Moving:** messages are ordinary Blood values; `str` and `Vec` fields are
  moved when you pass the message to `publish(move msg)`. Build a fresh one
  for each publish, or `.clone()` if you need to keep a copy.

## 3. Create a node and endpoints

```blood
// examples/minimal_node/src/main.blood (publisher side)
namespace minimal_node

pub fn main() -> u8 needs { std.sys.Stdio, std.sys.Net, std.sys.Threads, std.sys.Clock, std.sys.Poll, std.sys.Fs } {
    provide { flesh.FleshShm } {
        let peers: Vec<flesh.PeerConfig> = [
            flesh.PeerConfig {
                robot_id: 2,               // the other robot's id
                host: "127.0.0.1",         // the other robot's IP
                control_port: 17475,       // its UDP control port
                bulk_port: 17478,          // its TCP bulk port
            },
        ]
        let cfg = flesh.NodeConfig {
            robot_id: 1,                   // this robot's unique id
            control_port: 17476,           // our UDP control port
            bulk_port: 17477,              // our TCP bulk port
            discovery_port: 0,             // 0 disables beacons; e.g. 7401 enables discovery
            peers,
        }
        let node: flesh.Node = try {
            flesh.Node.new(cfg)?
        } catch {
            _ => return 1u8,
        }
        let cmd_pub: flesh.Publisher<DriveCmd> = try {
            node.advertise<DriveCmd>("cmd", flesh.Lane.Critical, drive_schema_id())?
        } catch {
            _ => {
                node.release()
                return 1u8
            },
        }
        defer cmd_pub.release()
        let run: flesh.RunningNode = try {
            node.start()?
        } catch {
            _ => return 1u8,
        }
        defer run.stop()

        let seq: u64 = 0
        let running: bool = true
        while running {
            seq += 1
            let msg = DriveCmd { seq: seq, vx: 0.5f32, omega: 0.1f32 }
            let _ = try {
                cmd_pub.publish(move msg)?
                true
            } catch {
                _ => false
            }
            std.time.sleep(std.time.millis(100))
        }
        0u8
    }
}
```

The subscriber side is the mirror image (`examples/talker_listener/src/listener.blood`):

```blood
let sub: flesh.Subscriber<DriveCmd> = try {
    node.subscribe<DriveCmd>("cmd", flesh.Lane.Critical, drive_schema_id())?
} catch {
    _ => {
        node.release()
        return 1u8
    },
}
defer sub.release()
let run: flesh.RunningNode = node.start()?   // after signing up endpoints
defer run.stop()

// In the receive loop (non-blocking, newest value wins):
match sub.take() {
    .Some(msg) => {
        // use msg.seq, msg.vx, msg.omega
    }
    .None => std.time.sleep(std.time.millis(1)),
}
```

### API summary

- **`flesh.Node.new(cfg) -> Node fails { std.sys.IoError }`**
  Binds the UDP control socket and TCP bulk listener. Call it before
  advertising/subscribing.
- **`node.advertise<M>(name, lane, schema_id) -> Publisher<M> fails { TopicError }`**
  Creates a typed publisher on topic `name`. `lane` is `flesh.Lane.Critical`
  or `flesh.Lane.BestEffort` (both use the UDP control plane; `Critical` is
  for deadline-bearing control traffic, `BestEffort` for chatter).
  `node.subscribe<M>(...) -> Subscriber<M>` is the matching receiver.
- **`node.advertise_tensor(name) -> TensorPublisher`** and
  **`node.subscribe_tensor(name) -> TensorSubscriber`** create tensor
  endpoints on the `Bulk` lane (schema is `flesh.tensor_schema_id()`).
  `TensorPublisher.publish(move tensor)` queues a `flesh.Tensor`
  (`Tensor.zeros(DType.F32, shape)`); `TensorSubscriber.take_latest()`
  returns `Option<flesh.Tensor>`.
- **`node.start() -> RunningNode fails { std.sys.IoError }`**
  Spawns the receive/bulk/discovery threads. Must be called inside
  `provide { flesh.FleshShm } { ... }`. `run.stop()` joins them.
- **`pub.publish(move msg) fails { PublishError }`**
  Sends to every configured peer (static peers plus live discovered peers,
  excluding this node's own `robot_id`). Errors: `NoPeers` (no destinations),
  `TooLarge`, `SendFailed`; `LaneNotDatagram` exists for class errors.
- **`sub.take() -> Option<M>`** returns the newest unread message and empties
  the slot (older unread values are dropped and counted as `superseded`).
  `sub.take_envelope() -> Option<MessageEnvelope<M>>` also gives `seq`,
  `send_ts_ns`, `recv_wall_ns`. `sub.stats()` returns a `StatsSnapshot`
  (sent, received, udp_gaps, sender_dropped, receiver_superseded, rejected,
  max_staleness_ns, deadline_misses, worst_late_ns).
- **Handles are linear:** `Publisher`, `Subscriber`, `TensorPublisher`,
  `TensorSubscriber`, `Node` and `RunningNode` consume/own OS resources. Use
  `defer endpoint.release()` right after creating an endpoint and
  `defer run.stop()` right after `start()` (they run in reverse order, so
  stop the node before releasing endpoints). Call `node.release()` only on
  error paths where `start()` was never called.

## 4. Wiring two programs together

- Give each program a distinct `robot_id`, its own `control_port`/`bulk_port`
  (UDP/TCP), and list the peer in `NodeConfig.peers` with the peer's host and
  ports.
- Both sides must use the same topic name, lane, and schema id.
- `discovery_port: 0` disables multicast beacons; a non-zero port (for
  example `7401`) enables UDP discovery, in which case publishers also send
  to discovered peers. Static `peers` still work when multicast is blocked.
- Local loopback peers use the same host (`127.0.0.1`); tensor topics
  automatically use the shared-memory slot files on the same host when
  available and fall back to TCP otherwise.

## 5. Run the examples

From the repo root:

```sh
# talker + listener in two shells
blood run talker_listener.listener.main -- --count 5
blood run talker_listener.talker.main -- --count 5

# minimal publisher node (build and run the binary)
cd examples/minimal_node
blood build minimal_node.main -o .build/minimal_node
.build/minimal_node
```

The full working sources are short: `examples/minimal_node/src/messages.blood`,
`examples/minimal_node/src/main.blood`, and the three files under
`examples/talker_listener/src/`.
