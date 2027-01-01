# Flesh actions — design

Status: implemented
Date: 2027-01-02
Repositories: `flesh`, `flesh-tools`, `flesh-examples`

## Intent

Add ROS 2-style goal/feedback/result actions on top of the existing service
transport:

- `.action` definitions compiled by `msgc` (Goal, Result, Feedback sections).
- Typed action servers and clients on `flesh.Node` with streaming feedback,
  cancellation, status, and final result.
- Live action discovery/inspection/invocation via `flesh action
  list|info|call`, plus completion and CLI cancellation.
- Action activity visibility in discovery metadata and an example/CI smoke.

## Non-goals

- Large action payloads beyond `MAX_SERVICE_PAYLOAD`.
- Action state machines persisted across node restarts.
- Authentication/authorization/encryption.

## Definition and generation

Actions live in `<package>/actions/<Name>.action` with exactly two `---`
separators (Goal --- Result --- Feedback). Fields use the same syntax and type
mapping as `.msg`/`.srv`; sections may be empty and duplicate fields within a
section are rejected. `msgc` generates `NameGoal`, `NameResult` and
`NameFeedback` structs with `flesh.Message` impls plus `impl flesh.Action for
NameGoal` exposing `action_type_name`, combined `action_schema_id`,
`result_schema_id` and `feedback_schema_id`. The combined schema id hashes the
canonical `ns.Name{goal:...;result:...;feedback:...}` form. `flesh build`,
`check`, `test`, `run`, `launch` and underlay staging compile `actions/`
alongside `messages/` and `services/`.

## Runtime

- `Node.advertise_action<Goal, Result, Feedback, H>(name)` validates names,
  schema ids and metadata limits, advertises action metadata and routes action
  frames to an action worker on the node's UDP control port.
- `Node.create_action_client<Goal, Result, Feedback>(name)` returns an
  `ActionClient` sharing the node's live service directory (which also stores
  advertised action metadata). `wait_for_action` polls discovery; `call(goal,
  timeout_ms)` selects the lowest-id matching server, retransmits the goal
  every 100 ms, collects feedback frames and returns `ActionCallResult {
  outcome: ActionResult<Result>, feedbacks: Vec<Feedback> }`.
- `ActionStatus` wire tags: `Succeeded=1`, `Canceled=2`, `Aborted=3`,
  `Rejected=4`. Action payload wrapper tags: goal request `1`, feedback `3`,
  result `4`, cancel `5`; frames use `FrameKind.Service`/`Lane.Service`.
- Servers run handlers on a dedicated executor thread per action, so the
  dispatching action worker stays responsive to new goals and cancels.
  Handlers are static `flesh.ActionHandler` implementations: `ctx.cancelled()`
  observes the shared cancel flag, and `ctx.send_feedback(...)` queues packed
  feedback (cap 64 pending in the context queue) for the action worker to
  transmit. Handlers remain pure (no capabilities needed).
- Goal requests are deduplicated by `(client id, source address, request id)`
  across active and completed (32-entry) goals; retransmits of a completed
  goal replay the cached result. Cancel frames mark the matching active goal;
  if the handler still returns Succeeded after a cancel was requested, the
  worker maps the final status to Canceled.
- `RunningNode.action_stats(action_id, schema_id)` exposes action activity
  counters; action worker shutdown cancels active goals, joins the executor
  and closes routes.

## Discovery metadata v5/v6

Metadata v5 extends v4 with:

- service activity last/max latency in microseconds;
- client service call counters (attempts, successes, failures, timeouts,
  in-flight);
- advertised actions (`action_id`, combined `schema_id`, name, type name);
- action activity (`goals`, `feedbacks`, `cancels`, `last_client_id`).

Metadata v6 appends advertised action clients (name, action id, schema id,
type name). Limits: 32 actions per node, 32 action clients per node, 4096-byte
action/client sections, 32 action activity entries, 32 client activity
entries; total packet remains 8192 bytes. Core and tools accept v1-v6 while
older decoders reject v6 without dual emission.
Core service/action directories remove nodes on `BYE`/expiry as before.

## CLI, completion and example

`flesh action list` groups active actions by `(action, type, schema)` with
servers/clients/goals/feedbacks/cancels columns; `action info <action>` shows
action id, groups, servers with host/port/activity/last caller, and active
clients with node/id/host/control port. `action call
<action> <Package.Action> <goal-json> [--timeout-ms N]
[--cancel-after-ms N]` resolves the local `.action` definition, encodes goal
JSON, matches active action schema, prints live feedback blocks and final
status/result, and can send a cancel frame after N ms from goal start.
Completion offers action subcommands, active action names (from the cache
including `action` lines), local `Package.Action` types and goal JSON
completion/templates. `flesh-examples` includes `fibonacci_action` and CI
smoke coverage for the core client, CLI list/info/call and feedback/result.
