(** Durable approval-input admission before model dispatch. No operation or
    queue is completed here. Fresh canonical history is the CAS source: it is
    read whole, whatever part of it the turn's history holds. Only when none
    is stored is the turn's own history saved, and only a whole one. The
    returned checkpoint is the whole history [keeper_name]'s turn goes on
    from. *)
val admit : ?co_inputs:(Keeper_approval_input_admission.identity * Agent_core.Types.message) list ->
  keeper_name:string -> session_dir:string -> identity:Keeper_approval_input_admission.identity ->
  message:Agent_core.Types.message -> Keeper_turn_history.t ->
  (Agent_core.Checkpoint.t, string) result
