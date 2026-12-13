(** The text the ACP host will receive, with this run's retained results.
    The prepared messages have already been projected, without the results.
    A measured host limit applies to the entire rendered text. Only when
    that text is too large do we try to carry the results by address, once,
    before the caller cuts history or refuses the message. Neither operation
    sends a prompt or acknowledges receipts. *)

type start =
  { prompt : string
  ; system_prompt_append : string option
  ; messages : Agent_core.Types.message list
  }

val start
  :  keeper_name:string
  -> driver:Runtime_acp_client.driver
  -> carrier:Keeper_client_tool_outbox.carrier
  -> use_meta_append:bool
  -> started_at:float
  -> goal:string
  -> project_within:
       (history_budget:int
        -> (Agent_core.Types.message list, Agent_core.Error.t Keeper_acp_start_fit.within_error) result)
  -> Keeper_official_client_host.prepared_turn
  -> (start, Agent_core.Error.t Keeper_acp_start_fit.failure) result
(** The messages include the exact carrier rendered in [prompt]. A system
    prompt sent on the separate metadata channel does not count towards the
    message limit. If the whole range still does not fit, [project_within]
    supplies shorter histories, excluding the carrier. Only a start that
    passes the measured host limit is returned. *)

val resume
  :  keeper_name:string
  -> driver:Runtime_acp_client.driver
  -> carrier:Keeper_client_tool_outbox.carrier
  -> held:Keeper_official_client_session_store.held_context list
  -> system_notice:string option
  -> goal:string
  -> Keeper_official_client_host.prepared_turn
  -> Keeper_official_client_host.resume_delivery
(** Measure the actual delta, including the system notice. A session already
    holding the receipts need not receive them again. The returned digest
    describes the form delivered, including on a switch. *)
