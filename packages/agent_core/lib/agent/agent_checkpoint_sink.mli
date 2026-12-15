(** Checkpoint persistence for input ownership and pipeline mutations.
    An explicit caller sink is the sole persistence authority when present.
    Otherwise a journal can commit a frozen candidate for its own invocation.
    Without either authority the transition remains in memory. *)

val persist_for_state
  :  ?purpose:Agent_lifecycle_laws.Authority.use
  -> Agent_types.t
  -> Agent_types.checkpoint_stage
  -> pending_input:Agent_input_request.pending option
  -> Types.agent_state
  -> (unit, Error.t) result
