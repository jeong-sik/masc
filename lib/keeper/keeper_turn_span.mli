(** Settle an admitted turn inside its span. Deliver its audit outcome
    outside the span before returning or resuming an exception. *)

type 'a t
type outcome = Keeper_transition_audit.completed_turn_outcome

val before_dispatch : 'a -> 'a t
(** A failed preparation with no provider span. *)

val observe :
  ?continuation_committed:(unit -> bool) ->
  on_return:('a -> outcome option) ->
  (unit -> 'a) -> 'a t
(** Call inside the span. The callback returns normally to the tracer
    even on cancellation. A committed continuation takes precedence over
    a subsequent exception. *)

val finish :
  ?continuation_committed:(unit -> bool) ->
  record:(outcome option -> unit) ->
  (unit -> 'a t) -> 'a
(** Record exactly once. Covers failures before the span callback starts
    and re-raises the original exception with its raw backtrace. *)
