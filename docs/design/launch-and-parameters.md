# Launch files and node parameters — design

Status: implemented (with launch v2 refinements)
Date: 2027-01-01
Repositories: `flesh`, `flesh-tools`, `flesh-examples`

## Intent

Add a ROS-like way to describe and run multi-node systems and configure nodes
without hard-coding values in Blood source:

- declarative YAML launch files in a package's `launch/` directory;
- typed node parameters with defaults, startup overrides, and live read-only
  inspection;
- CLI commands to list launch files, launch a set of nodes, and inspect active
  node parameters.

The Flesh three-repo split stays intact: core package is `std`-only,
`flesh-tools` is `std` + `msgc`, and examples use the core as a workspace
underlay.

## Decisions from the discussion

- Launch files are declarative YAML, not Blood code or JSON.
- `flesh launch list` lists launch files of a package (and all packages when
  no package is given).
- `flesh param get/list/dump` are read-only live inspection commands for this
  version. Live parameter mutation (`param set`) and a request/response
  parameter service are not included.
- Parameters are declared by nodes with typed defaults and can be overridden
  at startup by a launch file or `flesh run --param name=value`.
- Nodes publish declared parameter names, types and current values in their
  live discovery metadata.
- `flesh-tools` remains dependency-free, so it includes a small YAML subset
  parser rather than an external YAML library.

## Launch files

### Location and discovery

A package's launch files live in `<package>/launch/*.yaml`. Discovery follows
the same workspace priority as other `flesh` lookups: the current target
workspace first, then active workspace underlays in priority order. Package
collisions are resolved the same way as `flesh build`/`run` underlays.

`flesh launch list [package]` lists launch files:

- with `package`: only that package's launch files;
- without `package`: all launch files across packages visible in the current
  and active workspaces;
- output is a styled table with package, launch name (file name), optional
  description, and path.

`flesh launch [blood build flags...] <package> <launch> [--arg name=value ...]`
accepts the launch file name with or without the `.yaml` suffix. Build flags
are the same set accepted by `flesh build`/`flesh run`: `--dev`, `--release`,
`--symbols`, `--offline`, and `--target <triple>`. With no flag, Blood's
default profile is used. `--arg` splits at the first `=`; repeated `--arg`
names use the last value.

### YAML subset

The launch parser supports the subset needed by launch files:

- indentation-based mappings and sequences (spaces only; tabs rejected);
- inline flow sequences such as `["--count", "${count}"]`;
- comments outside quoted strings;
- unquoted, single-quoted and double-quoted scalar strings;
- booleans, decimal integers, floats and `null`;
- line/column errors for malformed files.

Unsupported YAML features (anchors/aliases, tags, multi-line block scalars,
multi-document files) are rejected with a clear error. The parser is internal
to `flesh-tools` and tested independently of launch execution.

### File schema

Top-level mapping:

```yaml
description: optional human-readable text
arguments:
  count: 5
nodes:
  - name: talker
    package: talker_listener
    executable: talker
    args: ["--count", "${count}"]
    env:
      FLESH_ROBOT_ID: "1"
      FLESH_CONTROL_PORT: "17464"
      FLESH_BULK_PORT: "17466"
    params:
      rate_hz: 10
  - name: listener
    package: talker_listener
    executable: listener
    args: ["--count", "${count}"]
    env:
      FLESH_ROBOT_ID: "2"
      FLESH_CONTROL_PORT: "17465"
      FLESH_BULK_PORT: "17467"
    params:
      rate_hz: 10
```

- `nodes` is required and must be a non-empty sequence.
- Each node requires `package`, `executable`; `name` is optional and defaults to
  `executable`. Launch `name` is the log/process label (matching the node's
  own `Node.open` name is recommended for `param` lookup by name).
- Duplicate launch node names are rejected.
- `args` is an optional sequence of scalars (converted to strings when passed
  to the executable), default empty.
- `env` is an optional mapping of environment variable names to scalar values.
  It overrides the parent environment for that child.
- `params` is an optional mapping of parameter names to non-null scalar values.
  Duplicate mapping keys are rejected by the YAML parser.
- `arguments` declares launch argument defaults; `--arg name=value` overrides
  them. `${name}` placeholders in scalar values are substituted from launch
  arguments. Unknown arguments, missing placeholders and undeclared `--arg`
  names are errors.
- Placeholder substitution produces a string; typed YAML scalar values remain
  typed for `params`. Node getters validate/coerce parameter overrides to the
  declared type.

### Launch execution

`flesh launch` resolves the target packages/entries using the existing
workspace + underlay logic. It always builds in a temporary staged workspace
(whether or not active workspaces are loaded), applies the requested build
flags to every entry, and builds each distinct `<package> <executable>` entry
once before starting any child. The staging workspace remains alive while
children run and is cleaned up after shutdown; loaded workspaces are never
modified.

- Each child receives its own args and environment. Its working directory is
  the original source directory of the package named in
  `flesh launch <package> ...` (the launch-owner package, not the temporary
  staging directory). Relative paths in launch `args` and `env` therefore
  resolve relative to that package root.
- The environment merge and `FLESH_PARAMS` construction follow the precedence
  rules under "Passing parameters".
- Child stdout/stderr are prefixed with `[<name>] ` so interleaved logs are
  attributable.
- If a child exits nonzero, the launcher terminates the other children and
  exits nonzero. If all children exit with success (or after Ctrl-C), the
  launcher returns accordingly; Ctrl-C stops all children and cleans up.
- If one child exits successfully while others still run, the remaining
  children continue until they finish or are stopped.
- Any launch-file validation error (YAML, argument substitution, env JSON,
  parameter merge, duplicate names, package/entry resolution) is reported
  before any child starts.

## Node parameters

### Node API

Nodes declare parameters with typed getters, before `Node.start`:

```blood
let rate_hz = node.param_u64("rate_hz", 2u64)?
let name = node.param_str("name", "talker")?
```

Supported typed getters: `param_bool`, `param_u64`, `param_i64`, `param_f64`,
`param_str`, with matching defaults and `fails { ParamError }`. Running nodes
can also mutate declared parameters in-process with `RunningNode.set_param`
(raw string) and `set_param_bool/u64/i64/f64/str`, sharing the canonicalisation,
revision bump, `param_wait_change` wakeup and metadata/event announcement path
of `flesh/set_parameter`; unknown names or invalid values return `false`
without changing state. `Node.set_lifecycle` chooses the initial advertised
lifecycle state, and `RunningNode.lifecycle`/`set_lifecycle` read or update
`NodeLifecycle` (`Starting`, `Ready`, `Degraded`, `Stopping`) in metadata byte
5 (legacy zero decodes as `Ready`). Parameter names
must be non-empty and at most 64 UTF-8 bytes; canonical values are at most 256
bytes. Declaring the same name twice is an error. Getters record the
declaration (name, type, final value) in the node so it can be announced in
discovery metadata. A node may declare at most 32 parameters and at most 4096
bytes of encoded parameter section; exceeding any limit fails the getter with
`ParamError.TooLarge` (or `ParamError.InvalidName` for an empty/oversized
name).

Override source: `Node.open` reads optional `FLESH_PARAMS` JSON set by
`flesh run`/`flesh launch`; low-level `Node.new` nodes (explicit config) use
defaults and do not read the environment. Getters coerce scalar/string
overrides to the requested type and fail on incompatible values:

- `bool`: JSON boolean or string `true`/`false`;
- `u64`: non-negative JSON integer or decimal string within range;
- `i64`: signed JSON integer or decimal string within range;
- `f64`: finite JSON number or finite decimal string;
- `str`: JSON string, or a boolean/number scalar converted to its canonical
  string; `null`, arrays and objects are rejected.

Values are stored/displayed in canonical string form (booleans as `true`/
`false`, integers as decimal, `f64` as finite decimal).

### Passing parameters

Parameter maps are merged per key, never by replacing the whole variable:

1. inherited parent environment `FLESH_PARAMS` (if set);
2. node `env.FLESH_PARAMS` for `flesh launch` (if set);
3. highest precedence: launch node `params` or `flesh run --param` values.

The final map is serialized as one JSON object into the child's
`FLESH_PARAMS`. Unspecified keys from lower-precedence maps are preserved.

- `flesh run [blood build flags...] [--param name=value ...] <package> <node>
  [args...]`: `--param` is repeatable; `--param` is parsed only before the
  node (args after the node are passed to the executable, as today). CLI
  values split at the first `=`; the value is parsed as a JSON boolean,
  number, or quoted string when valid, otherwise treated as a raw string.
  `null` is rejected. Repeated names use the last value. If no `--param` is
  supplied, inherited `FLESH_PARAMS` is passed through unchanged.
- Launch YAML `params`: typed YAML scalars (except `null`) merged over the
  node's env/inherited `FLESH_PARAMS`. `env.FLESH_PARAMS` must be a JSON
  object if present.
- Invalid JSON, a non-object `FLESH_PARAMS`, or `null` parameter values are
  reported before children start.
- Nodes that do not declare a parameter ignore overrides for it.
- Parameter values are startup-only in this version; no live mutation.

## Live parameter introspection

The node discovery metadata packet is extended to carry declared parameters:
name, type tag (`bool=1`, `u64=2`, `i64=3`, `f64=4`, `str=5`) and canonical
value. Metadata protocol version becomes 2. The v2 layout is the v1 packet
followed by `u16 parameter_count` and entries `(u16 name_len, u8 type,
u16 value_len, name bytes, value bytes)`. Decoding version 1 remains supported
with an empty parameter list.

Size limits are fixed and enforced, never truncated or split across packets:

- at most 32 parameters per node, name 1-64 bytes, canonical value at most 256
  bytes, encoded parameter section at most 4096 bytes (enforced by the getters);
- total metadata packet at most 8192 bytes (checked before `Node.start` spawns
  any thread; startup fails if topics plus parameters exceed it);
- all discovery receive buffers (core and `flesh-tools`) are raised to 8192
  bytes; malformed, oversized, or truncated packets fail decode.

Compatibility is one-way: v2 decoders accept v1 and v2 packets, while v1
decoders reject v2 packets as `BadVersion`. The 18-byte `FLBE` beacon and
`BYE` packet are unchanged, so old readers still see peers but not v2
topic/parameter metadata. There is no dual emission; upgrade `flesh-tools`
before core nodes when live introspection is needed.

`flesh param` commands use the existing live discovery observation path with
`--timeout-ms` (default 1300 ms). Target accepts active node name or numeric
id:

```sh
flesh param get <node-name|id> <param-name> [--timeout-ms N]
flesh param list <node-name|id> [--timeout-ms N]
flesh param dump <node-name|id> [--timeout-ms N]
```

- `get` prints only the canonical value (script-friendly); missing node/param
  is an error with nonzero exit.
- `list` prints declared parameter names and types in declaration order.
- `dump` prints names, types and values for the node.
- If multiple active nodes share a target name, the command reports ambiguity
  and suggests using the node id.
- The active cache used by completion is extended with parameter names so
  `flesh param get node <TAB>` can complete parameter names.

## CLI integration

- `flesh launch list [package]`
- `flesh launch [blood build flags...] <package> <launch> [--arg name=value ...]`
- `flesh run [blood build flags...] [--param name=value ...] <package> <node> [args...]`
- `flesh param get|list|dump ...`
- Help text, shell completion (bash/zsh/fish): launch subcommands/packages/
  launch names, param subcommands/node names/param names, `--arg`/`--param`
  options.
- YAML parser errors include file path and line/column.

## Docs and examples

- Update core `USER_GUIDE.md`, `ARCHITECTURE.md`, and `TRANSPORT.md` for
  parameters and metadata v2.
- Add `flesh-tools` CLI reference entries for launch/param/run `--param`.
- Add a runnable `launch/talker_listener.yaml` example and demonstrate a node
  parameter on the talker/listener example (e.g. configurable rate/count) and
  `flesh param get/list/dump` in the smoke test/docs.
- Update examples README with launch/param usage.

## Constraints and non-goals

- Blood 0.0.28 pinned, Linux only, no new packages/dependencies.
- Existing 18-byte discovery beacon and `BYE` behavior remain unchanged.
- No live parameter mutation/service, launch namespaces/remapping, respawn
  policies, conditional launch expressions, or YAML anchors/tags/block scalars.
- Underlay staging must not modify loaded workspaces.

## Testing

- Core: metadata v1/v2 encode/decode with params and size-limit/error cases;
  parameter getters defaults/overrides/coercion/error cases; merge precedence
  through `FLESH_PARAMS`; metadata announces params.
- Tools: YAML subset parser valid/malformed cases; launch file listing with
  workspaces/underlays; launch argument substitution and validation; parameter
  env merge precedence; launch build flags passed through; child cwd equals
  launch-owner package root; launch process orchestration with fake or real
  entries; `param get/list/dump` output and errors using live/fake metadata;
  completion for new commands/options.
- Examples CI: `flesh launch list talker_listener`, run the launch example,
  and inspect `flesh param get/list/dump` against live nodes in the smoke test.


## Launch v2 refinements

Implemented after live parameters:

- Node `enabled`: literal boolean or scalar/placeholder resolving to
  `true`/`false`; disabled nodes are filtered before duplicate-label checks and
  builds, and a launch file must enable at least one node.
- Launch argument validation: duplicate argument names are rejected; an
  argument with a `null` default is required and must be supplied with
  `--arg`, otherwise validation fails before building.
- Respawn policy: `respawn_max` limits restarts (0/absent = unlimited) and the
  restart delay doubles per attempt from `respawn_delay_ms` up to
  `respawn_max_delay_ms` (default 30000 ms; second-based aliases accepted).
- Exit policy: `on_exit: default|ignore|shutdown`; default keeps the original
  nonzero-stops-siblings behavior, `ignore` ignores exit codes, and `shutdown`
  stops siblings on any exit (including 0) while preserving the exit status.
- Parameter watch integrates with the same launch/parameter environment:
  `flesh param set` changes are observable through `param watch` and
  `RunningNode.param_wait_change`.
