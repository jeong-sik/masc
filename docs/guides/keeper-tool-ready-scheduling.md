# Resource-ready ordinary Tool execution

Ordinary Tool execution already supports declared `Concurrent` calls. Calls
whose producer resolves exact occupied resources also support disjoint effects
in parallel. The planner describes dependencies and the executor dispatches ready
calls. Composition has its own dependency executor.

## Before and after

Consider three prepared calls in input order:

- A occupies resource X and is slow.
- B occupies resource Y and finishes earlier.
- C conflicts with B on Y, but has no conflict with A.

| Boundary | Before | After |
|---|---|---|
| Initial admission | A and B run concurrently. | A and B run concurrently. |
| C admission | Wait for the entire A/B wave. | Wait for B's actual settlement and check for a known fatal failure. |
| C vs. A | C waits even though the resources are disjoint. | C can overlap A while no fatal failure is known. |
| Completion | Return ordered results after all started work settles. | Return ordered results after all started work settles. |

Ignoring setup and scheduling overhead, the old completion bound is
`max(A, B) + C`; the new bound is `max(A, B + C)`. These are dependency formulas,
not measured durations. There is no benefit when the actual critical path is
unchanged. A dense conflict graph can still have quadratically many edges.

## Declared concurrency limits

The minimum declared limit in a scoped group bounds running handlers through
observer settlement. Undeclared groups retain their existing parallelism.
For input A(X), B(X), C(Y) with two slots, A and C can start. B waits on A's
settlement without taking a worker. Counting B as a worker could block C
indefinitely if A needed C to make progress.

The coordinator keeps each waiting call on its first unsettled predecessor.
On settlement it resumes checking that call's remaining edges. All initial
roots are queued before newly ready successors. The coordinator drains
available settlements before dispatching more work, so a queued successor
can lose admission if an observer fails while capacity is occupied.

Every earlier conflicting call is a predecessor, including one that is itself
waiting. Settlement includes the existing observers and journal boundaries, not
just the handler returning. Multiple read/write claims and producer-supplied
ancestry keep their existing conflict rules. Original result order is preserved.

## Failure, recovery and surrounding boundaries

The initial roots form one admitted concurrent cohort. A hook, observer or
durability failure stops admission of new successors once it is known. Calls
already admitted still settle; their actual completed results remain available.
A successor may start before an unrelated root fails later. Removing the wave
join intentionally permits that overlap; the later failure cannot undo an
effect that already started. An ordinary model-visible Tool error keeps its
existing non-aborting behavior.

Opaque unscoped `Concurrent` regions and ordinary `Serial` calls still wait for
the whole preceding region. Terminal calls remain isolated, restored durable
occurrences retain their serialized recovery path, and cancellation still closes
the execution scope and prepared resources. Unstarted calls produce no invented
invocation, attempt or completion. Resource claims grant no additional permission
or replay authority.

`schedule.batch_index` and `schedule.batch_size` retain the deterministic planned
wave coordinates. They describe the plan, not a record of simultaneous execution
or a requirement to join every earlier wave. Hooks and projections must use actual
invocation lifecycle evidence to infer start/finish order.

## Checking execution

The Agent Core resource-scoped execution tests cover a multi-resource successor chain overlapping
an unrelated root, suppression after a known peer failure, preservation of a
successor started before a later failure, and cancellation of predecessor waiters.
The bounded scenario uses actual dependencies between handlers. A regression
that consumes a slot while waiting prevents the independent handler from
releasing its peer.

A future matched comparison should freeze the same Tool inputs, resource
bindings, hooks, persistence and provider conditions. Join actual start/finish
observations by the original Tool occurrence and invocation identities. Record
successor start after its last real predecessor, unrelated sibling overlap,
whole-batch completion, failed/unfinished samples and scheduler overhead. A
planned wave number alone cannot measure resource waiting.

Preparation still happens up front and this change adds no provider request. It
does not reduce model reasoning time, request bytes, TUI refresh time or
admission-to-first-useful-action time by itself. See
[Keeper preparation measurement](keeper-preparation-measurement.md) for those
separate boundaries.
