(** What the ledger keeps about the range a fresh ACP session sent, and where a count past the limit moves the next one. *)

type sent_start =
  { openings : Runtime_model_input_tail_window.openings
  ; place : Keeper_request_start.place
  }

val ledger_request : system_prompt:string -> tools:Agent_core.Tool.t list -> sent_start -> Keeper_model_input_ledger.request

val seed_past_max_context : keeper_name:string -> runtime_id:string -> session_id:string -> input_limit:Llm_provider.Input_budget.t -> librarian_front:Keeper_turn_driver_try_provider.continuity option -> turn_start:Keeper_carried_front.turn_start -> openings:Runtime_model_input_tail_window.openings -> (runtime_id:'a -> openings:'b -> Keeper_carried_front.seed_read) option -> (runtime_id:'a -> openings:'b -> Keeper_carried_front.seed_read) option
