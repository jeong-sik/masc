(** What a chat request's turn starts from, read before anything is asked of a
    runtime. *)

type t =
  { meta : Keeper_meta_contract.keeper_meta
  ; profile_defaults : Keeper_types_profile.keeper_profile_defaults
  ; publication_recovery : Keeper_publication_recovery_availability.turn_context
  ; keeper_turn_id : int
  ; turn_ref : Ids.Turn_ref.t
  ; dispatch_snapshot : Runtime.keeper_dispatch_snapshot
  ; base_dir : string
  ; binding : Keeper_direct_native_continuation.binding
      (** The operation the turn runs, in the session of its trace. *)
  ; operation : Keeper_chat_operation.t
  ; source : Keeper_chat_operation_payload.decoded_source
  ; resume : Keeper_turn_resume.t
  ; approval : Keeper_direct_gate_continuation.admission option
      (** The decided approval the turn takes along ({!Keeper_turn_resume.load}). *)
  ; input_restarts_used : int
      (** How often the request already ran again from its input. *)
  }

val admit :
  ctx:_ Keeper_types_profile.context ->
  keeper_turn_id:int ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  string ->
  (t, Keeper_request_outcome.t) result
(** [admit ~ctx ~keeper_turn_id ~operation_id keeper_name] takes up the claimed
    operation. During server start it waits for this Keeper's Add-ons within
    the same bound as its heartbeat, then reads the current turn resources.
    Only an actual wait opens a live [Addon_start_wait] on this operation.
    Its end does not certify that every worker started.
    An operation that stalled with nothing saved starts from its
    admitted input like any other. [Error] ends the request. *)
