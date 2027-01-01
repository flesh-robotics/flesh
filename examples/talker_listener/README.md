# Talker and listener

A minimal publisher/subscriber pair, the Flesh equivalent of the ROS 2
`demo_nodes_cpp` talker/listener tutorial.

- **talker**: publishes a `HelloMsg { seq, data }` with data
  `"Hello World: N"` on the topic `chatter` every 500 ms and prints
  `Publishing: 'Hello World: N'`.
- **listener**: subscribes to `chatter` and prints `I heard: Hello World: N`
  for each message.

Both sides use the `BestEffort` lane (UDP control plane) with schema
`schema_id("talker_listener.HelloMsg.v1")`; the message and all default
ports live in `src/chatter.blood`.

## Two-terminal walkthrough

From the repository root, start the listener in one terminal:

```sh
blood run talker_listener.listener.main
```

Then start the talker in a second terminal:

```sh
blood run talker_listener.talker.main
```

The listener prints:

```
listener: waiting for 'chatter' on UDP 17465
I heard: Hello World: 1
I heard: Hello World: 2
...
```

and the talker prints:

```
talker: publishing 'Hello World: N' on 'chatter' (UDP 17465)
Publishing: 'Hello World: 1'
Publishing: 'Hello World: 2'
...
```

Both programs run until you end them (Ctrl-C in their shell); `--count 0`
(the default) means no message limit. They can be started in either order:
until the listener is up the talker's UDP sends are simply dropped, and
once the listener starts it receives every message from then on. Stopping
one side does not stop the other.

If `blood` is not on `PATH` in a fresh shell, run
`export PATH="$HOME/.local/bin:$PATH"` first, and make sure the shell is in
the repository root (or build and run the binaries below, which need no
`blood` at run time).

To bound a run, use `--count N`:

```sh
# terminal 1: exit after 5 messages
blood run talker_listener.listener.main -- --count 5
# terminal 2: send 5 messages, then exit
blood run talker_listener.talker.main -- --count 5
```

## Local smoke test

```sh
./examples/talker_listener/run_local.sh
```

The script builds both programs into `.build/`, runs the listener with
`--count 5` and the talker with `--count 5`, checks the expected lines, and
prints `talker/listener OK`.

## Building and running binaries

```sh
cd examples/talker_listener
blood build talker_listener.listener.main -o .build/listener
blood build talker_listener.talker.main -o .build/talker
```

Then run `.build/listener` in one shell and `.build/talker` in another
(foreground in each); both run until Ctrl-C. The binaries work from any
working directory.

## CLI options

- `talker [--peer HOST] [--count N]` — `--peer` is the listener host
  (default `127.0.0.1`); `--count N` stops after `N` messages (default `0`
  runs until interrupted).
- `listener [--count N]` — stops after receiving `N` messages (default `0`
  runs until interrupted).

## Two hosts

On the listener host:

```sh
.build/listener
```

On the talker host:

```sh
.build/talker --peer <listener-ip>
```

The listener binds UDP control port 17465 and TCP 17467; the talker binds UDP
17464 and TCP 17466 and sends to `<listener-ip>:17465`. Open UDP 17465
inbound on the listener host (and the talker's UDP 17464 for the return
path).

## Defaults and files

| File | Contents |
| --- | --- |
| `src/chatter.blood` | `HelloMsg`, topic name, schema id, robot ids and ports |
| `src/talker.blood` | publisher program (`talker_listener.talker.main`) |
| `src/listener.blood` | subscriber program (`talker_listener.listener.main`) |
| `run_local.sh` | loopback smoke test |

Default ports: talker control UDP 17464, bulk TCP 17466; listener control
UDP 17465, bulk TCP 17467. Each program creates a `flesh.Node` with
`discovery_port: 0`, a static peer on the talker side (127.0.0.1 by
default), one endpoint (`advertise<HelloMsg>` or `subscribe<HelloMsg>`), and
runs until interrupted or `--count` is reached.

Unlike ROS 2, Flesh V1 does not rely on implicit DDS discovery for this
example: the talker has the listener as a static peer. For dynamic peers and
multicast beacons see `examples/two_robot`, and for tensor topics see that
demo's `camera` topic.
