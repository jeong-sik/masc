module Ledger = Keeper_model_input_ledger

type sent = Keeper_carried_range.sent_request

(* The atoms the answered request carried, with the message that opens them:
   the ledger's positions count from this history, and the turn record outlives
   it. *)
let answered_window ({ request; openings; _ } : sent) =
  match request.ends with
  | Carried_atoms _ ->
    Runtime_model_input_tail_window.carried_front openings ~first_atom:request.first_atom
    |> Option.map (fun front -> request.atom_count - request.first_atom, front)
  | No_atom_carried ->
    (* The floor (#39013) is an answer too. A later scan of the records must
       meet it and drop it; without it the scan would walk past and bring back
       an older front that the floor made untenable. *)
    Some
      ( 0
      , if request.atom_count = 0
        then Model_input_front.Stored.Empty_history
        else Model_input_front.Stored.Floor )
;;

let report_window (ctx : Keeper_attempt_context.try_provider_ctx) ~runtime_id (sent : sent) =
  match answered_window sent with
  | Some (transmitted_atoms, model_input_front) ->
    Option.iter
      (fun observe ->
         observe
           { Turn_record.runtime_profile = runtime_id
           ; window =
               { transmitted_atoms; measurement = Turn_record.Wire_shape; model_input_front }
           })
      ctx.turn.on_response_observed_model_input
  | None ->
    (* [ends] was read off the same openings, so a carried front has its
       opener. The line says so if that ever stops holding. *)
    Log.Keeper.warn
      ~keeper_name:ctx.turn.keeper_name
      "model input response window not recorded runtime=%s first_atom=%d atom_count=%d: the \
       history the request composed from opens no atom at its front"
      runtime_id
      sent.request.first_atom
      sent.request.atom_count
;;

let usage_of (response : Agent_core.Types.api_response) =
  let counts = Agent_core.Types.reported_tokens response in
  Option.bind counts.reported_input_tokens (fun input_tokens ->
    let cache = Agent_core.Types.attributed_cache_usage response in
    Ledger.usage_of_counts ~input_tokens ~cache_read_input_tokens:cache.cache_read_input_tokens)
;;

(* An ordinary step is one line per provider call, so it goes out at debug. The
   events that change what the ledger can attribute are rare and go out at
   info. *)
let log_observation ~keeper_name ~runtime_id (observation : Ledger.observation) =
  let line = Yojson.Safe.to_string (Ledger.observation_to_json observation) in
  match observation.event with
  | Appended _ | Repeated ->
    Log.Keeper.debug ~keeper_name "model input ledger runtime=%s %s" runtime_id line
  | Started | Front_moved _ | Front_cut_through_block _ | Front_widened | Prefix_changed
  | History_reset ->
    Log.Keeper.info ~keeper_name "model input ledger runtime=%s %s" runtime_id line
;;

let record
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~(state : Keeper_attempt_state.attempt_state)
      (sent : sent)
      response
  =
  let keeper_name = ctx.turn.keeper_name in
  let runtime_id = ctx.request_runtime_id () in
  report_window ctx ~runtime_id sent;
  let observation =
    Ledger.Table.observe_with_opens_turn
      ~opens_turn:sent.opens_turn
      ~keeper_name
      ~runtime_id
      ~session_id:(Keeper_attempt_context.ledger_session ctx)
      ~openings:sent.openings
      ~request:sent.request
      ~usage:(usage_of response)
  in
  state.ledger := Some observation.ledger;
  log_observation ~keeper_name ~runtime_id observation;
  Ledger.last_input_tokens observation.ledger
;;

let hooks ctx ~(state : Keeper_attempt_state.attempt_state) =
  Agent_core.Hooks.on_after_turn (fun ~turn:_ response ->
    let input_tokens =
      (* An answer to no request this attempt composed: its count is not the
         tool boundary's, and that boundary closes nothing. *)
      Option.bind !(state.last_request) (fun sent -> record ctx ~state sent response)
    in
    Keeper_turn_input_limit.watch_answered state.rollover ~input_tokens)
;;
