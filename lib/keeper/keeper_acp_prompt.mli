(** The text the ACP host will receive, with this run's retained results.
    The prepared messages have already been projected, without the results.
    A measured host limit applies to the entire rendered text. Only when
    that text is too large do we try to carry the results by address, once,
    before the caller cuts history or refuses the message. Neither operation
    sends a prompt or acknowledges receipts. *)

type results =
  { snapshot : Keeper_client_tool_outbox.snapshot
  ; start_carrier : Keeper_client_tool_outbox.carrier
  ; resume_carrier : Keeper_client_tool_outbox.carrier
  ; record_delivery : Keeper_official_client_host.transmitted_model_input -> unit
  }

val results_for_run
  :  base_path:string
  -> keeper_name:string
  -> viewer:Keeper_client_tool_outbox.viewer
  -> read_media:Keeper_client_tool_outbox.media_reader option
  -> (Keeper_official_client_host.prepared_turn -> (results, string) result)
(** The returned function prepares results for each successive attempt after
    turn hooks. Load only once. The two candidates share the snapshot and
    derived readings, but a rejected resume plan cannot shorten a fresh
    start. Call [record_delivery] with the transmitted input so an authorized
    capacity retry can retain the delivered form. If the reader changes,
    rebuild a previously delivered address with the new reading instructions
    before the retry reserves space for it. Acceptance and acknowledgement remain with the caller. *)

type start =
  { prompt : string
  ; system_prompt_append : string option
  ; messages : Agent_core.Types.message list
  }

val start
  :  ?reduce_previous:(unit -> bool)
  -> keeper_name:string
  -> driver:Runtime_acp_protocol.driver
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
    supplies shorter histories, excluding the carrier. A successful
    [reduce_previous] returns [Over] before trying smaller histories, so
    the caller can reassemble this range once. Only a start that
    passes the measured host limit is returned. An error after a successful
    switch leaves this candidate's carrier by address. A discarded plan
    must not determine the form of another candidate. *)

val resume
  :  keeper_name:string
  -> driver:Runtime_acp_protocol.driver
  -> carrier:Keeper_client_tool_outbox.carrier
  -> held:Keeper_official_client_session_store.held_context list
  -> system_notice:string option
  -> goal:string
  -> Keeper_official_client_host.prepared_turn
  -> Keeper_official_client_host.resume_delivery
(** Measure the delta including [system_notice]. The caller removes the
    standing system blocks replaced by that notice from [held], checks
    the final message limit before dispatch and settles only the selected
    input. The returned candidate may still be too large.

    Only the same form counts as held. A new run starts inline even when
    the previous run sent an address. If the text fits now, deliver it:
    an address digest proves neither that a reader was available nor that
    the temporary blob survived offline maintenance. When the text still
    exceeds the limit, validate or republish the blob before a matching
    address may be omitted (retained-results RFC sections 4.3 and 11.8). *)
