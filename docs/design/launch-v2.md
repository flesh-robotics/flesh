# Launch v2 — design

Status: implemented
Date: 2027-01-01
Repositories: `flesh`, `flesh-tools`, `flesh-examples`

## Intent

Extend the launch-file milestone with ROS-style composition and resilience:

- namespaces applied to node names, topics and services;
- name remappings for topic and service lookup;
- recursive launch includes with argument, namespace and remapping scope;
- respawn policy for long-running nodes.

## Launch YAML additions

- Top-level optional `namespace` (scalar) and `remappings` (mapping
  `from: to` or sequence of `from:=to` strings) apply to every node in the
  file.
- Top-level `includes` (sequence) or `include` (mapping or sequence) loads
  other launch files from the same or another visible package:
  `{ package?, file|launch, args?, namespace?, remappings? }`. `package`
  defaults to the current file's package. Include files are resolved as
  `<package>/launch/<file>.yaml` (the `.yaml` suffix is optional), include
  cycles and missing files are errors, and node names must be unique across
  the whole expanded launch. Includes are expanded in declaration order;
  each include's `args` mapping overrides the included file's `arguments`
  defaults, and `${name}` substitution applies to all include scalar fields.
- Node fields add optional `namespace`, `remappings`, `respawn` (boolean) and
  `respawn_delay_ms` (non-negative integer; `respawn_delay` in seconds is
  also accepted). Defaults: no namespace, no remappings, `respawn: false`,
  500 ms delay.
- Namespace composition normalizes to a leading-slash path with no trailing
  slash (`/fleet/left/robot1`). Node labels in launch logs are the namespace
  path without the leading slash plus the node name (`fleet/left/talker`);
  duplicate labels are rejected, so equal short names in different
  namespaces are distinct. Remappings merge parent-scope rules first, then
  file/include rules, then node rules; later rules for the same source win.

## Runtime application

Core `Node.open` reads two environment variables (launch sets them for each
child, after node `env` overrides so launch configuration wins):

- `FLESH_NAMESPACE`: normalized namespace. The effective node name is
  namespace-expanded when set and is used for default hashed robot id/ports;
  relative topic, tensor-topic and service names become `/ns/name`.
  Absolute names (leading `/`) are unchanged.
- `FLESH_REMAPPINGS`: `from:=to;from2:=to2` list. For each advertised,
  subscribed, tensor or service name, core expands the namespace and applies
  rules matching the raw name, the expanded name, or the namespace-expanded
  `from`; a relative `to` is namespace-expanded and an absolute `to` is used
  as-is. `Node.new` nodes have no namespace/remappings unless configured
  through their explicit config; CLI and static peers are unchanged.

## Respawn

A launch worker runs one thread per node. With `respawn: true`, after the
child exits while the launch is not stopping, the worker logs the exit,
waits `respawn_delay_ms`, and starts a new generation with the same command,
args, cwd and environment (including launch env and parameters). Spawn
failures stop that node (no tight respawn loop). A nonzero exit of a
respawned node does not stop its siblings; a nonzero exit of a non-respawn
node still stops the whole launch. Ctrl-C/SIGTERM or any launch stop sets a
shared stop flag, terminates all current children, and workers then exit
without respawning. Launch return codes remain 130/143 for signals and 1 for
other failures.

## Docs and tests

- Core tests cover namespace normalisation/composition, remap parsing,
  resolution precedence, `Node.open` effective name and remapped topic
  delivery.
- Tools tests cover include args/namespaces/remap merging, duplicate labels,
  invalid include/remap/respawn inputs, and respawn after killing a child
  plus no restart on launcher shutdown.
