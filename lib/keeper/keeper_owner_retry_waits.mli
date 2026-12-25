(** Deferred runtime retries and input restarts: what they wait for, and the
    wakes that look again. The Owner never polls on its own; a wake is a command
    a sleeping fiber sends to its mailbox. *)

val arm_before_next_command : Keeper_owner_actor.t -> unit
(** Arm the wake that retries an availability fence or a channel read that
    failed. *)

val rearm_cooling_wake : Keeper_owner_actor.t -> unit
(** Arm the wake of the next cooling retry, if one is cooling. *)

val queue_cutoff : Keeper_owner_actor.t -> (float, Keeper_owner_error.error) result
(** The one instant a queue change judges every retry by, after the waits due by
    then were looked at again. *)

val defer :
  Keeper_owner_actor.t ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  execution_digest:Agent_core_sha256.t ->
  continuation:Keeper_semantic_execution.runtime_retry ->
  retry_wait:Keeper_owner_command.runtime_retry_wait option ->
  (Keeper_chat_operation.t, Keeper_owner_error.error) result

val defer_input_restart :
  Keeper_owner_actor.t ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  execution_digest:Agent_core_sha256.t ->
  restart:Keeper_semantic_execution.input_restart ->
  (Keeper_chat_operation.t, Keeper_owner_error.error) result

val observe :
  Keeper_owner_actor.t -> answer:((unit, Keeper_owner_error.error) result -> unit) -> unit
(** The cooling wake fired: look at every held wait again. *)

val wake_drain :
  Keeper_owner_actor.t -> answer:((unit, Keeper_owner_error.error) result -> unit) -> unit
