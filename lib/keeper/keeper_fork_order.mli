(** Shared ordering for ordinary Keeper turns and native channel forks.
    The Keeper Owner serializes admissions, claims and readiness reads. *)
val may_start :
  base_path:string -> keeper:string -> meta:Keeper_meta_contract.keeper_meta option ->
  unavailable:(unit -> unit) -> Keeper_chat_operation.t -> bool
(** Partially apply once per claim or readiness transaction. The captured
    predicate lazily observes one journal snapshot for the entire batch.
    [unavailable] distinguishes a failed read from a known held room. *)

val lifetime_changed :
  Keeper_meta_contract.keeper_meta option -> Keeper_meta_contract.keeper_meta option -> bool

val pending_turn :
  Keeper_chat_operation_store.t -> Keeper_fork_dialogue.address ->
  (bool, Keeper_chat_operation_store.error) result
(** Look for earlier ordinary work, including running and batched operations. *)

val waiting_in_room :
  path:string -> Keeper_fork_dialogue.address ->
  (bool, Keeper_chat_operation_store.error) result
(** The same read for a reader outside the Owner, by the queue's path. A
    queue that does not exist yet has nothing waiting. *)
