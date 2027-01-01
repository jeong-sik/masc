type event = Keeper_hooks_agent_core_cost_events.assembled_cost_event_payload

let prepare ~agent_name ~task_id ~trace_id ~keeper_turn_id ~agent_core_turn_ordinal
    ~model ~usage ~usage_projection ?response_id ?runtime_attempt ?conversation
    ~resolution_status ?terminal_usage_reported ?telemetry () =
  let input_tokens, output_tokens, cost_usd, read, write =
    match usage with
    | None -> 0, 0, None, None, None
    | Some (s : Keeper_usage_resolution.sample) ->
      s.input_tokens, s.output_tokens, s.cost_usd, s.cache_read_input_tokens,
      s.cache_creation_input_tokens
  in
  Keeper_hooks_agent_core_cost_events.assemble_cost_event_payload
    ~agent_name ~task_id ~trace_id ~keeper_turn_id ~agent_core_turn_ordinal
    ~model ~input_tokens ~output_tokens ~cost_usd ~usage_projection
    ~usage_missing:(Option.is_none usage) ?cache_read_input_tokens:read
    ?cache_creation_input_tokens:write ?response_id ?runtime_attempt ?conversation
    ~resolution_status ?terminal_usage_reported ?telemetry ()
;;

let conversation_of_basis = function
  | Keeper_usage_resolution.Conversation_counter { conversation_id; position; _ } ->
    Some (conversation_id, position)
  | Keeper_usage_resolution.Per_request
  | Keeper_usage_resolution.Turn_total
  | Keeper_usage_resolution.Unavailable -> None
;;

let attempts ~agent_name ~trace_id ~keeper_turn_id resolved =
  List.map
    (fun (resolved : Keeper_turn_spend.resolved) ->
       let reading = resolved.reading in
       prepare
         ~agent_name
         ~task_id:(Keeper_turn_spend.task_id reading)
         ~trace_id
         ~keeper_turn_id
         ~agent_core_turn_ordinal:reading.ordinal
         ~model:reading.model
         ~usage:resolved.resolution.delta
         ~usage_projection:
           (Cost_ledger.Resolved_attempt_delta
              { routing_run_id = resolved.routing_run_id
              ; lane_attempt_index = resolved.lane_attempt_index
              ; runtime_id = resolved.runtime_id
              ; reading_index = reading.reading_index
              })
         ~response_id:reading.response_id
         ~runtime_attempt:
           (resolved.routing_run_id, resolved.runtime_id, resolved.lane_attempt_index)
         ?conversation:(conversation_of_basis reading.basis)
         ~resolution_status:resolved.resolution.status
         ())
    resolved
;;

let publish ~masc_root ~agent_name events =
  List.fold_left
    (fun written event ->
       let row = Keeper_hooks_agent_core_cost_events.publish ~masc_root ~agent_name event in
       match written with Error _ -> written | Ok () -> row)
    (Ok ()) events
;;

let write ~masc_root ~agent_name ~trace_id ~keeper_turn_id resolved =
  attempts ~agent_name ~trace_id ~keeper_turn_id resolved |> publish ~masc_root ~agent_name
;;
