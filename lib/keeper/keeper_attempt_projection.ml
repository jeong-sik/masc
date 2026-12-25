module Outbox = Keeper_client_tool_outbox

(* The retained results as the next request carries them, with their size in
   the ledger's bytes. Read on every composition: a refusal can switch the
   carrier to its address form between two compositions of one request. Each
   form is measured once. *)
let measured_carrier carrier =
  let measure () =
    Outbox.carrier_message carrier
    |> Option.map (fun message ->
      let bytes =
        Keeper_message_measurement.offload_model_input_cpu (fun () ->
          Keeper_context_core.message_measurer () message)
      in
      message, bytes)
  in
  let inline = lazy (measure ()) in
  let by_address = lazy (measure ()) in
  fun () ->
    match Outbox.carrier_form carrier with
    | Outbox.Inline -> Lazy.force inline
    | Outbox.By_address -> Lazy.force by_address
;;

(* The carrier rides on every request and is no atom of the history, so the
   ledger counts it with the request's tail. The composition writes
   [last_request] anew each time. *)
let count_in_tail (state : Keeper_attempt_state.attempt_state) bytes =
  state.last_request
  := Option.map
       (fun (sent : Keeper_carried_range.sent_request) ->
          { sent with
            request = { sent.request with tail_bytes = sent.request.tail_bytes + bytes }
          })
       !(state.last_request)
;;

(* Both lists get the carrier at the same position, so they stay parallel. *)
let with_carrier ~message ~wire (request : Keeper_request_composition.composed)
  : Keeper_request_composition.composed
  =
  { history = Outbox.place_carrier message request.history
  ; wire = Outbox.place_carrier wire request.wire
  }
;;

let model_input
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~state
      ~witness
      ~agent_cell
      ~carrier
      (config : Runtime_agent.config)
  =
  let open Result.Syntax in
  let compose_history =
    Keeper_request_composition.bounded_model_input_projection
      ctx
      ~state
      ~agent_cell
      ~media_store:config.media_store
      ~provider_config:config.provider_cfg
  in
  let retained =
    match carrier with
    | None -> fun () -> None
    | Some carrier -> measured_carrier carrier
  in
  let compose_with_retained messages =
    match retained () with
    | None -> compose_history messages
    | Some (message, bytes) ->
      let* wire =
        Agent_core.History.to_wire_message config.media_store message
        |> Result.map_error (fun error -> Agent_core.Error.Media error)
      in
      let* request = compose_history messages in
      Keeper_attempt_witness.carried_retained_results witness;
      count_in_tail state bytes;
      Ok (with_carrier ~message ~wire request)
  in
  let compose messages =
    Keeper_attempt_witness.composing witness;
    let+ request = compose_with_retained messages in
    Keeper_attempt_witness.composed witness request;
    request.wire
  in
  match ctx.request_input with
  | Keeper_turn_continuity.Sessionless _ ->
    fun messages -> Result.map Agent_core.Agent.one_request (compose messages)
  | Keeper_turn_continuity.Keeper_history { continuity; _ } ->
    let rungs = Keeper_size_refusal_ladder.history_rungs ctx ~state ~continuity in
    fun messages ->
      let+ request = compose messages in
      Keeper_in_run_candidates.of_request ctx ~state ~rungs ~compose messages request
;;
