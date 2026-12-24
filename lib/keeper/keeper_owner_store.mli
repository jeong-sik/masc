(** The Owner's reads and writes of its two stores, behind the fences that a
    failed store raises.

    A fenced operation store refuses work with [Store_fenced]. {!recover} lifts
    an availability fence by closing and reopening the store; an integrity fence
    stays until a restart. *)

val metadata_fault_detail : Keeper_owner_actor.metadata_fault -> string

val commit_metadata :
  Keeper_owner_actor.t -> Keeper_owner_reducer.transition -> (unit, Keeper_owner_error.error) result
(** Write the transition, then take its state and tell the readers what moved.
    On an error the actor keeps the state it had. *)

val recover : Keeper_owner_actor.t -> (unit, Keeper_owner_error.error) result
(** Lift an availability fence, unless a chat child holds the store. The rows no
    child holds any more are settled first. *)

val run :
  Keeper_owner_actor.t -> label:string ->
  (Keeper_chat_operation_store.t -> ('a, Keeper_chat_operation_store.error) result) ->
  ('a, Keeper_chat_operation_store.error) result
(** Call the store as it is, with no look at the fence and no publication. *)

val read :
  Keeper_owner_actor.t -> label:string ->
  (Keeper_chat_operation_store.t -> ('a, Keeper_chat_operation_store.error) result) ->
  ('a, Keeper_owner_error.error) result
(** Read while the fence may be up. A closed handle answers the recorded fault. *)

val write :
  Keeper_owner_actor.t -> label:string ->
  (Keeper_chat_operation_store.t -> ('a, Keeper_chat_operation_store.error) result) ->
  ('a, Keeper_owner_error.error) result
(** {!recover}, run the command, then {!finish_write}. *)

val finish_write :
  Keeper_owner_actor.t -> ('a, Keeper_chat_operation_store.error) result ->
  ('a, Keeper_owner_error.error) result
(** What follows every command: remove the checkpoints it released, and publish
    the queue as it is now. *)

val refresh_readiness : Keeper_owner_actor.t -> (unit, Keeper_owner_error.error) result
(** Publish the queue again although no row changed. *)

val reopen_if_missing : Keeper_owner_actor.t -> (unit, Keeper_owner_error.error) result
(** Make a new store when the file was removed with a deleted Keeper. *)

val record_error : Keeper_owner_actor.t -> Keeper_chat_operation_store.error -> Keeper_owner_error.error
(** Raise the fence this error calls for, if any. *)

val release_committed_checkpoints : Keeper_owner_actor.t -> unit

val read_projection :
  Keeper_owner_actor.t -> (Keeper_operation_inventory.operation_projection, Keeper_owner_error.error) result

val publish_queue_change : Keeper_owner_actor.t -> Keeper_operation_inventory.operation_projection -> unit

val project_execution :
  Keeper_owner_actor.t ->
  claimed_operation_id:Keeper_chat_operation.Operation_id.t option ->
  operations:Keeper_chat_operation.t list ->
  Keeper_operation_runner.operation_execution ->
  unit
(** Hand a settled batch to the runner's [on_execution_settled]. *)

val remember_if_fenced : Keeper_owner_actor.t -> Keeper_chat_operation.Operation_id.t option -> unit
(** Keep the leader whose settled batch could not be read, so {!recover} hands
    it to the runner. *)
