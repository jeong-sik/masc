(** What an Owner reads from its operation store: how many operations wait, which one runs, and the batches a restart cut off. *)

module Chat_operation = Keeper_chat_operation

type operation_projection =
  { queued_count : int
  ; oldest_queued_created_at : float option
      (** When the oldest of [queued_count] operations was admitted. *)
  ; has_claimable_queued : bool
      (** Original queued executions eligible for claim at the last Owner
          mutation or retry wake. Approval waits and cooling retries are
          excluded. Reading this projection performs no store I/O. *)
  ; channel_observation_due : bool
      (** A previous read could not establish which native rooms were
          held. The Owner retries without fencing unrelated operations. *)
  ; next_runtime_retry_wake : float option
      (** Next cooling retry deadline, sampled at the same instant as readiness.
          The Owner arms this deadline even if it has passed since sampling. *)
  ; running_operation_id : Chat_operation.Operation_id.t option
  ; terminal_count : int
  ; interrupted_count : int
  ; store_unavailable : bool
  }

type operation_acceptance =
  { operation : Chat_operation.t
  ; existing : bool
  ; queued_count : int
  }

type connector_acceptance =
  | Ordinary_turn of operation_acceptance
  | Channel_fork of Keeper_fork_admission.receipt

val operation_projection_equal : operation_projection -> operation_projection -> bool

val run_operation_store : label:string -> (unit -> ('a, Keeper_chat_operation_store.error) result) -> ('a, Keeper_chat_operation_store.error) result

val read_operation_projection : meta:Keeper_meta_contract.keeper_meta option -> base_path:string -> keeper:string -> Keeper_chat_operation_store.t -> now:float -> (operation_projection, Keeper_chat_operation_store.error) result

val interrupted_batches : Keeper_chat_operation_store.t -> Chat_operation.t list -> (Keeper_chat_operation_store.Operation.t list, Keeper_chat_operation_store.error) result

val release_committed_checkpoints : keeper_name:string -> session_root:string -> Keeper_chat_operation_store.t -> unit

val log_restart_settlement : keeper_name:string -> observations:(Keeper_chat_operation_settlement.restart_native_call * ('a, 'b) result) list -> interrupted_here:(Keeper_chat_operation_settlement.restart_native_call -> bool) -> unit
