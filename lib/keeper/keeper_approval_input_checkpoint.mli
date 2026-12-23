(** Durable approval-input admission before model dispatch. No operation or
    queue is completed here. Fresh canonical history is the CAS source. The
    returned checkpoint is the history [keeper_name]'s turn goes on from. *)
val admit : ?co_inputs:(Keeper_approval_input_admission.identity * Agent_core.Types.message) list ->
  keeper_name:string -> session_dir:string -> identity:Keeper_approval_input_admission.identity ->
  message:Agent_core.Types.message -> Agent_core.Checkpoint.t ->
  (Agent_core.Checkpoint.t, string) result
