# Minimal node with a generated message

`messages/DriveCmd.pulse` defines a custom message:

```
u64 seq
f32 vx
f32 omega
```

`tools/pulsec.py` compiles it into `src/generated/drive_cmd.blood`
(`DriveCmd` struct + `impl flesh.Message` carrying the schema id). The node
code in `src/main.blood` has no addresses or ports: it calls
`flesh.Node.open("minimal_node")` and `node.advertise<DriveCmd>("cmd", ...)`.

## Build and run

```sh
./examples/minimal_node/build.sh    # regenerate message code, then blood build
./examples/minimal_node/.build/minimal_node
```

(or from this directory: `blood build minimal_node.main -o .build/minimal_node`
after running the generator with `python3 ../../tools/pulsec.py --namespace minimal_node messages src/generated`).

`Node.open` reads its transport settings from the environment (all optional):

| Variable | Default | Meaning |
| --- | --- | --- |
| `FLESH_ROBOT_ID` | hash of node name | unique robot id |
| `FLESH_CONTROL_PORT` | `20000 + hash(name) % 10000` | UDP control port |
| `FLESH_BULK_PORT` | `30000 + hash(name) % 10000` | TCP bulk port |
| `FLESH_DISCOVERY_PORT` | 7401 | UDP discovery port (0 = off) |
| `FLESH_PEERS` | empty | static peers `host:control:bulk;host:control:bulk` |

Example with a listener on loopback:

```sh
FLESH_ROBOT_ID=1 FLESH_CONTROL_PORT=17476 FLESH_BULK_PORT=17477 \
FLESH_PEERS="127.0.0.1:17465:17467" .build/minimal_node
```
