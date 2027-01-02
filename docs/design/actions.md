# Flesh actions — design

Status: implemented (metadata v7 active goals/client activity, per-goal handler threads, ActionCall handles, fragment retry/ACK, admin cancel)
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
  advertised action metadata plus static peers from the node configuration).
  `wait_for_action` polls discovery; `submit(goal, timeout_ms)` and its alias
  `call_async(goal, timeout_ms)` start the goal on a background worker and
  immediately return an `ActionCall<Result, Feedback>` handle whose methods
  are `goal_id()`, `cancel()`, `take_feedback()`, `wait()` and `release()`.
  Blocking `call(goal, timeout_ms)` is `submit` followed by `wait()` and
  returns `ActionCallResult { outcome: ActionResult<Result>, feedbacks:
  Vec<Feedback> }` with the remaining feedback drained from the handle.
  `take_feedback` lets callers stream feedback while the goal runs; `cancel`
  sends a cancel frame and waits for the final result; `release` cancels the
  remote goal, aborts the local worker and joins it promptly. Every handle
  must be consumed with `wait()` or `release()`. The selected endpoint prefers
  a matching discovered server (lowest robot id) and falls back to the
  lowest-id configured static peer when discovery is disabled.
- `ActionStatus` wire tags: `Succeeded=1`, `Canceled=2`, `Aborted=3`,
  `Rejected=4`. Action payload wrapper tags: goal request `1`, feedback `3`,
  result `4`, cancel `5`; frames use `FrameKind.Service`/`Lane.Service`.
- Servers run each accepted goal on its own OS handler thread (bounded by
  `ACTION_MAX_ACTIVE = 16` active goals per action), so long-running goals run
  concurrently while the dispatching action worker stays responsive to new
  goals, feedback, ACKs and cancels. Finished handler threads are joined and
  reaped; if spawning fails the worker falls back to inline handler execution.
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
  counters; `RunningNode.action_goals(action_id, schema_id)` lists active
  goal ids with caller id, `ActionGoalStatus` (`Running`/`CancelRequested`)
  and age in milliseconds; `RunningNode.cancel_action_goal(action_id,
  schema_id, goal_id)` requests server-side cancellation; and
  `RunningNode.action_client_stats(action_id, schema_id)` exposes client
  attempt/success/failure/timeout/in-flight counters and last/max latency.
  Action worker shutdown cancels active goals, joins the executor and closes
  routes.
- Action goals, results and feedbacks larger than `MAX_SERVICE_PAYLOAD` are
  split into 0x7f fragment envelopes (`message_id`, `offset`, `total_len`)
  and reassembled up to `MAX_SERVICE_MESSAGE` (1 MiB). Feedback uses a
  per-worker fragment message id so multi-fragment feedback streams remain
  independent. Admin cancel frames use wrapper tag `6` and the frame sequence
  as the target goal id.
- Fragmented results and feedback use a sender-side retry outbox: frames are
  resent every `FRAGMENT_RETRY_NS` (100 ms) until the receiver returns a 0x7e
  ACK carrying `(message_id, acked_schema_id)`, up to `FRAGMENT_MAX_ATTEMPTS`
  (10) retries and 32 queued messages per worker. Receivers bound fragment
  state to 16 in-flight messages / 4 MiB, reject malformed offsets, totals and
  chunk lengths, ignore duplicate chunks, and expire stale assemblies after
  `FRAGMENT_MAX_AGE_NS` (2 s, checked on push and on control-loop idle ticks).

## Discovery metadata v5-v7

Metadata v5 extends v4 with:

- service activity last/max latency in microseconds;
- client service call counters (attempts, successes, failures, timeouts,
  in-flight);
- advertised actions (`action_id`, combined `schema_id`, name, type name);
- action activity (`goals`, `feedbacks`, `cancels`, `last_client_id`).

Metadata v6 appends advertised action clients (name, action id, schema id,
type name). Metadata v7 appends active goals (`action_id`, `schema_id`,
`goal_id`, `client_id`, status tag `1` running / `2` cancel-requested,
`age_ms`; at most 16 announced per packet) and action client activity
(`action_id`, `schema_id`, attempts, successes, failures, timeouts, in-flight,
last/max latency in microseconds; at most 32 entries). Action activity or
client state changes bump the shared action table revision, and discovery
re-announces metadata immediately on the next 1 ms loop iteration plus the
normal 1 s beacon cadence. Limits: 32 actions per node, 32 action clients per
node, 4096-byte action/client sections, 32 action activity entries, 32 client
activity entries, 16 active goals; total packet remains 8192 bytes. Core and
tools accept v1-v7 while older decoders reject v7 without dual emission.
Core service/action directories remove nodes on `BYE`/expiry as before.

## CLI, completion and example

`flesh action list` groups active actions by `(action, type, schema)` with
servers/clients/active/goals/feedbacks/cancels columns; `action info <action>`
shows action id, groups, servers with host/port/activity/last caller and the
active goal list (`goal=<id> caller=<node/id> status=<running|cancel-requested>
age=<ms>ms`), plus active clients with node/id/host/control port and client
activity/latency counters. `action call
<action> <Package.Action> <goal-json> [--timeout-ms N]
[--cancel-after-ms N] [--peer HOST:PORT]` resolves the local `.action`
definition, encodes goal JSON, prints the generated goal id, matches active
action schema (or uses `--peer` to skip discovery), prints live feedback
blocks and final status/result, and can send a cancel frame after N ms from
goal start. `action cancel <action> <goal-id> [--timeout-ms N]` finds the
active goal in discovery metadata and sends admin-cancel frames to its server.
Client and server calls fragment payloads above 60,000 bytes up to 1 MiB and
ACK/retry fragmented results and feedback until delivery.
Completion offers action subcommands, active action names (from the cache
including `action` lines), local `Package.Action` types and goal JSON
completion/templates. `flesh-examples` includes `fibonacci_action` and CI
smoke coverage for the core client, CLI list/info/call and feedback/result.
