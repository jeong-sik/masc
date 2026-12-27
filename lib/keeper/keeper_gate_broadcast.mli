(** Signals that what [Query.dashboardGate] answers changed. *)

val approval_rules_changed_event : string
(** The [type] of the event {!approval_rules_changed} sends. *)

val approval_rules_changed : unit -> unit
(** Broadcast a signal-only [approval_rules_changed] event: the standing
    approval rules changed. Consumers ask [Query.dashboardGate] again. A
    broadcast exception is counted and logged; {!Eio.Cancel.Cancelled}
    propagates. *)
