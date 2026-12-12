(** One dashboard read of the durable queue and reaction evidence for a
    collection of wakes. The resolver observes queue owners before the ledger
    reads. A transfer can refresh an owner previously observed as absent.
    This is not a transaction across stores. *)

type t

val capture : config:Workspace.config -> Schedule_domain.wake_record list -> t
(** Read-only, non-compacting. Resolve exact occurrences, then read each
    resolved owner's reaction ledger in one batch. The caller owns worker dispatch. *)

val queue : t -> keeper_name:string -> Keeper_event_queue_persistence.snapshot_with_errors

val disposition :
  t ->
  keeper_name:string ->
  stimulus_id:string ->
  (Server_schedule_consumers.resolved_occurrence_disposition, string) result

type reaction =
  | Observed of Keeper_reaction_ledger.event_queue_reaction_evidence_outcome
  | Failed of Keeper_reaction_ledger.event_queue_reaction_evidence_error
  | Not_captured

val reaction : t -> keeper_name:string -> stimulus_id:string -> string * reaction
(** Return the owner and evidence together so a transfer cannot accidentally
    pair the original Keeper's ledger with the new owner's name. *)

val reaction_for_wake : t -> Schedule_domain.wake_record -> reaction option
(** [None] when the receipt has no exact Keeper stimulus identity. *)
