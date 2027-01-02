# Launch v2 — design

Status: implemented (advanced behavior: hooks, readiness, depends_on gating, expressions, rotating logs, respawn policies, shutdown windows)
Date: 2027-01-01
Repositories: `flesh`, `flesh-tools`, `flesh-examples`

## Intent

Extend the launch-file milestone with ROS-style composition and resilience:

- namespaces applied to node names, topics and services;
- name remappings for topic and service lookup;
- recursive launch includes with argument, namespace and remapping scope;
- respawn policy for long-running nodes;
- lifecycle/readiness hooks, richer conditions, log levels/redirection,
  per-exit respawn policies and graceful shutdown windows.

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

## Advanced launch behavior

- **Richer conditions**: node `enabled` and include `enabled` accept either a
  YAML boolean or a condition expression after `${name}` placeholder
  substitution. Expressions support boolean literals, quoted/unquoted string
  and numeric operands, `==`, `!=`, `<`, `<=`, `>`, `>=`, `not`/`!`,
  `and`/`&&`, `or`/`||` and parentheses. A disabled include is skipped before
  file resolution; a file must still enable at least one node overall.
- **Lifecycle/readiness hooks**: node `hooks` maps `on_start`, `on_ready` and
  `on_exit` to either a shell command string (`sh -c`) or an argv sequence;
  `${arg}` substitution applies. Hooks inherit the child environment plus
  `FLESH_EVENT`, `FLESH_NODE` and `FLESH_EXIT_CODE`; hook exit codes are
  logged as lines. Node `readiness` accepts `log` (substring that marks the
  node ready when a stdout/stderr line contains it), `delay_ms`, and
  `timeout_ms`; ready is announced once both delay and log (if configured)
  are satisfied, `on_ready` hooks run, and a timeout logs an error and stops
  the launch with exit 1. `on_start`/`on_ready`/`on_exit` hooks run for every
  respawn generation.
- **Logging**: node `log_level` (`debug|info|warn|error`, default `info`)
  filters lines classified by leading `debug:`/`[debug]`, `warn:`/`warning:`/
  `[warn]`, `error:`/`fatal:`/`[error]` markers (unmarked lines are info).
  `log_file` appends filtered lines to a file (relative to the launch-owner
  package root) with the `[label] ` prefix; `log_console: false` suppresses
  console lines while keeping the file. Optional `log_rotate_bytes` (0 =
  unlimited) rotates the file before a line would exceed the limit, shifting
  `log_file` -> `.1` -> ... and keeping `log_rotate_keep` old files (default
  1; 0 discards old content). `log_rotate_bytes` requires `log_file`. Hook
  results and readiness messages remain visible.
- **Dependencies and lifecycle state**: node `depends_on` accepts a scalar or
  sequence of dependency names (namespace-qualified labels or unique short
  names). Unknown, ambiguous, self and cyclic dependencies are rejected before
  building or spawning. Nodes with dependencies start in `pending` state and
  are spawned only after every dependency reaches `ready` (readiness hooks/log/
  delay when configured, otherwise process start); independent nodes start
  immediately. A dependency that exits before ever becoming ready fails the
  launch instead of leaving dependents waiting. Launch logs lifecycle
  transitions as `[label] lifecycle: pending|starting|ready|restarting|
  stopping|exited|failed`; the existing `[label] ready` readiness line remains.
  Once started, dependencies do not restrict stop signalling or respawn
  generation timing.
- **Per-exit respawn**: `respawn_on` accepts `any`/`always` (default),
  `success` (code 0), `failure`/`nonzero`, or a sequence of exit codes
  `0..255`; a node only respawns when both `respawn: true` and the policy
  match. Existing `respawn_max` and backoff limits still apply.
- **Shutdown windows**: top-level `shutdown_timeout_ms` (default 2000 ms)
  sets the grace period before SIGKILL, and per-node `shutdown_timeout_ms`
  overrides it. On stop (signal, failure, readiness timeout or `on_exit:
  shutdown`), each active child receives SIGTERM and is independently
  SIGKILLed when its own deadline expires; exiting children are skipped.

## Docs and tests

- Core tests cover namespace normalisation/composition, remap parsing,
  resolution precedence, `Node.open` effective name and remapped topic
  delivery.
- Tools tests cover include args/namespaces/remap merging, duplicate labels,
  invalid include/remap/respawn inputs, respawn after killing a child plus no
  restart on launcher shutdown, condition expressions and disabled includes,
  lifecycle/readiness hooks, log filtering/redirection, per-exit respawn
  policies and graceful shutdown windows.
