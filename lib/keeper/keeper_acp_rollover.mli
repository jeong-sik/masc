(** When an ACP session has filled its window, and the marker that makes the next turn open a fresh one. *)

val rollover_threshold : float

val effective_context_limit_tokens : context_size:int option -> input_limit:Llm_provider.Input_budget.t -> int

type rollover =
  { used_tokens : int
  ; limit_tokens : int
  }

val rollover_of_usage : context_used:int option -> context_size:int option -> input_limit:Llm_provider.Input_budget.t -> threshold:float option -> rollover option

val rollover_before_resume : is_gate_continuation:bool -> threshold:float option -> input_limit:Llm_provider.Input_budget.t -> Runtime_acp_connection.session_context option -> rollover option

val record_rollover_marker : base_path:string -> keeper_id:string -> runtime_id:string -> session_id:string -> unit

val rollover_marker_matches : base_path:string -> keeper_id:string -> runtime_id:String.t -> session_id:String.t -> bool

val clear_rollover_marker : base_path:string -> keeper_id:string -> unit

val prefer_handoff_for_start : planned_fresh_rollover:bool -> force_fresh_retry:bool -> bool
