(** The HTTP caller knows the original reason again, even when the
    persistent queue has retained only its digest. *)
type t

val request :
  operator_operation_id:string -> source_ref:Agent_core_sha256.t -> source_incarnation:int64 ->
  reason:string -> t

val current : t -> Keeper_event_queue_state.accepted_cancellation -> bool

(** Recompute both the isolated reason and the complete v1 transition
    commitment. Other disposition kinds always conflict. *)
val compact : t -> Keeper_event_queue_state.projected_disposition_witness -> bool
