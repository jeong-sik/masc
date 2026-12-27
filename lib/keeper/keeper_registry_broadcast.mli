(** SSE broadcast helpers for keeper lifecycle events.

    Pure side-effect wrappers — no registry state read or written. *)

(** Broadcast a signal-only [keeper_composite_changed] SSE event to observer
    and presence sessions and to external subscribers.

    The payload is intentionally minimal: keeper [name] + wall-clock
    [ts_unix]. It is *not* the authoritative composite snapshot.
    Consumers must re-fetch [/api/v1/keepers/:name/composite] to observe
    the new state. See docs/SYSTEM-EVENT-AND-SNAPSHOT-INVENTORY.md
    §Read Model Rules.

    A broadcast that raises is counted and logged ({!Sse_announcement.send}).
    [Eio.Cancel.Cancelled] propagates so cancellation semantics are
    preserved. *)
val composite_changed : name:string -> ts_unix:float -> unit

(** Broadcast [keeper_phase_changed]: the Keeper went from [prev_phase] to
    [new_phase] on [event]. It fails as {!composite_changed} does. *)
val phase_changed :
  name:string ->
  prev_phase:Keeper_state_machine.phase ->
  new_phase:Keeper_state_machine.phase ->
  event:Keeper_state_machine.event ->
  ts_unix:float ->
  unit
