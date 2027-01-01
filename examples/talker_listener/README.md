# Talker and listener

A minimal publisher/subscriber pair, the Flesh equivalent of the ROS 2
`demo_nodes_cpp` talker/listener tutorial.

- **talker**: publishes `HelloMsg { seq, data }` with data `"Hello World: N"`
  on the topic `chatter` every 500 ms and prints
  `Publishing: 'Hello World: N'`.
- **listener**: subscribes to `chatter` and prints `I heard: Hello World: N`
  for each message.

The message is defined in `messages/HelloMsg.pulse` and compiled by
`tools/pulsec.py` into `src/generated/hello_msg.blood`. Both programs call
`flesh.Node.open("talker")` / `flesh.Node.open("listener")`; addresses, ports
and peers come from `FLESH_*` environment variables, not from code.

## Local smoke test

```sh
./examples/talker_listener/run_local.sh
```

The script regenerates the message code, builds both programs into
`.build/`, runs the listener with `--count 5` and the talker with
`--count 5` on loopback ports, checks the expected lines, and prints
`talker/listener OK`.

## Two-terminal walkthrough

From the repository root, build once:

```sh
cd examples/talker_listener
python3 ../../tools/pulsec.py --namespace talker_listener messages src/generated
blood build talker_listener.listener.main -o .build/listener
blood build talker_listener.talker.main -o .build/talker
```

Shell 1 (listener):

```sh
FLESH_ROBOT_ID=2 FLESH_CONTROL_PORT=17465 FLESH_BULK_PORT=17467 .build/listener
```

Shell 2 (talker; the static peer points at the listener):

```sh
FLESH_ROBOT_ID=1 FLESH_CONTROL_PORT=17464 FLESH_BULK_PORT=17466 \
FLESH_PEERS="127.0.0.1:17465:17467" .build/talker
```

The talker prints `Publishing: 'Hello World: N'` and the listener prints
`I heard: Hello World: N`. Both run until Ctrl-C; `--count N` bounds a run.
They can be started in either order (the talker's UDP datagrams are dropped
until the listener binds its port). You can also run them with `blood run`
from the repository root:

```sh
FLESH_ROBOT_ID=2 FLESH_CONTROL_PORT=17465 FLESH_BULK_PORT=17467 \
blood run talker_listener.listener.main -- --count 5
FLESH_ROBOT_ID=1 FLESH_CONTROL_PORT=17464 FLESH_BULK_PORT=17466 \
FLESH_PEERS="127.0.0.1:17465:17467" \
blood run talker_listener.talker.main -- --count 5
```

## Two hosts

On the listener host:

```sh
FLESH_ROBOT_ID=2 FLESH_CONTROL_PORT=17465 FLESH_BULK_PORT=17467 .build/listener
```

On the talker host:

```sh
FLESH_ROBOT_ID=1 FLESH_CONTROL_PORT=17464 FLESH_BULK_PORT=17466 \
FLESH_PEERS="<listener-ip>:17465:17467" .build/talker
```

Open UDP 17465 inbound on the listener host (and the talker's UDP 17464 for
the return path). `FLESH_PEERS` supports several entries separated by `;`.

## Files and options

| File | Contents |
| --- | --- |
| `messages/HelloMsg.pulse` | message definition (`u64 seq`, `string data`) |
| `src/generated/hello_msg.blood` | generated struct + `flesh.Message` impl |
| `src/chatter.blood` | topic name constant |
| `src/talker.blood` | publisher program (`talker_listener.talker.main`) |
| `src/listener.blood` | subscriber program (`talker_listener.listener.main`) |
| `run_local.sh` | regenerate + loopback smoke test |

CLI: `talker [--count N]`, `listener [--count N]` (`0` = run until
interrupted). Environment: `FLESH_ROBOT_ID`, `FLESH_CONTROL_PORT`,
`FLESH_BULK_PORT`, `FLESH_DISCOVERY_PORT`, `FLESH_PEERS` (see
`docs/USER_GUIDE.md`).
