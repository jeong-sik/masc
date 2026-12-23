(** Fresh direct messages may share one invocation only when their typed actor,
    reply destination and per-turn instructions agree. The normal queue batches
    only a contiguous compatible prefix, so another conversation remains ahead
    of messages admitted after it. The store excludes continuations. *)
val select : Keeper_chat_operation_queue.batch_selector

val member_blocks : message:string -> user_blocks:Keeper_multimodal_input.user_input_block list ->
  Keeper_multimodal_input.user_input_block list
(** One member's blocks as the model reads them: its message as a text block
    first, unless its own blocks already carry text. *)

val supplies_message : message:string -> user_blocks:Keeper_multimodal_input.user_input_block list -> bool
(** Whether this member contributes its own message to the combined input.
    An identical text block from a different member does not count. *)

val run_id : Keeper_chat_operation.Operation_id.t -> string
(** [keeper-operation-run-<operation id>]: the run an operation is, which its
    turns' [Run_started] and the wire's [RUN_STARTED] and run end name. *)

val event_for_member : operation_id:Keeper_chat_operation.Operation_id.t ->
  Keeper_chat_events.keeper_chat_event -> Keeper_chat_events.keeper_chat_event
(** One shared computation, separate request-bound live/replay event identities. *)
