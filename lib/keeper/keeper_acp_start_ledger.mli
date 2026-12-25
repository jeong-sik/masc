(** What the ledger keeps about the range a fresh ACP session sent, and where a count past the limit moves the next one. *)

type sent_start =
  { openings : Runtime_model_input_tail_window.openings
  ; place : Keeper_request_start.place
  }

val seed_past_max_context : keeper_name:string -> runtime_id:string -> session_id:string -> input_limit:Llm_provider.Input_budget.t -> librarian_front:Keeper_turn_continuity.continuity option -> turn_start:Keeper_carried_front.turn_start -> openings:Runtime_model_input_tail_window.openings -> (runtime_id:'a -> openings:'b -> Keeper_carried_front.seed_read) option -> (runtime_id:'a -> openings:'b -> Keeper_carried_front.seed_read) option

val observe_count
  :  keeper_name:string
  -> runtime_id:string
  -> session_id:string
  -> system_prompt:string
  -> tools:Agent_core.Tool.t list
  -> used_tokens:int
  -> sent_start
  -> unit
(** Writes the agent's count for the range a fresh session sent, so that the
    next start can read the size signal. [used_tokens] is what the session
    holds after the turn, the count a rollover reads: the range and what the
    turn added, which the next turn's input carries at least. The turn's
    [usage.inputTokens] would not do. ACP reports it for the turn, summed over
    every model request (on Muse also over reviews and observers), so it is
    the input of no request. *)
