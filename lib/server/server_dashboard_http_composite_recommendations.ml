open Server_dashboard_http_composite_claims


let fleet_fsm_action_payload ~keeper_name ~kind ~reason ~snapshot ~execution =
  `Assoc
    [ "source", `String "fleet_fsm"
    ; "kind", `String kind
    ; "keeper", `String keeper_name
    ; "reason", `String reason
    ; "phase", Json_util.string_opt_to_json (json_string "phase" snapshot)
    ; "turn_phase", Json_util.string_opt_to_json (json_string "turn_phase" snapshot)
    ; "execution", execution
    ]
;;

let fleet_fsm_message_payload ~keeper_name ~reason ~snapshot ~execution =
  let open Result.Syntax in
  let+ message = Prompt_registry.render_prompt_template Prompt_names.keeper_fleet_diagnose
    ["keeper_name", keeper_name; "reason", reason] |> Result.map String.trim in
  match
    fleet_fsm_action_payload ~keeper_name ~kind:"diagnose" ~reason ~snapshot ~execution
  with
  | `Assoc fields ->
    `Assoc (fields @ [ "direct_reply", `Bool true; "message", `String message ])
  | other -> other
;;

let composite_recommended_actions_json ~keeper_name ~snapshot ~execution ~attention =
  let execution =
    if attention.cra_execution_current && attention.cra_blocker_source <> Some Registry_failure
    then execution
    else `Null
  in
  let reason = Option.value ~default:"runtime_attention" attention.cra_reason in
  let make action severity reason suggested_payload : Operator_digest_types.recommended_action =
    { action; target_id = Some keeper_name; severity; reason; suggested_payload }
  in
  let probe action_reason =
    Ok (make
      Operator_action_catalog.Keeper_probe
      Operator_digest_types.Sev_warn
      action_reason
      (fleet_fsm_action_payload ~keeper_name ~kind:"probe" ~reason ~snapshot ~execution))
  in
  let message action_reason =
    fleet_fsm_message_payload ~keeper_name ~reason:action_reason ~snapshot ~execution
    |> Result.map (make Operator_action_catalog.Keeper_message
         Operator_digest_types.Sev_warn action_reason)
  in
  let recover action_reason =
    Ok (make
      Operator_action_catalog.Keeper_recover
      Operator_digest_types.Sev_bad
      action_reason
      (fleet_fsm_action_payload
         ~keeper_name
         ~kind:"recover"
         ~reason:action_reason
         ~snapshot
         ~execution))
  in
  let actions =
    match attention.cra_response with
    | No_response -> []
    | Inspect_effect -> [ probe Keeper_turn_disposition.effect_review_action ]
    | Inspect_operator_action -> [ probe reason ]
    | Inspect_setup ->
      [ probe ("Inspect configuration/auth blocker: " ^ reason)
      ; message ("Resolve configuration/auth blocker: " ^ reason)
      ]
    | Inspect_stop ->
      [ probe ("Inspect stop-requested keeper shutdown: " ^ reason)
      ; message ("Confirm keeper shutdown or supervisor reap: " ^ reason)
      ]
    | Inspect_idle ->
      [ probe ("Inspect idle composite: " ^ reason)
      ; message ("Diagnose idle composite trigger gap: " ^ reason)
      ]
    | Inspect_stall ->
      [ probe ("Refresh stale runtime evidence: " ^ reason)
      ; recover ("Controlled keeper recovery for runtime stall: " ^ reason)
      ]
  in
  `List
    (actions
     |> List.filter_map (function
       | Ok action -> Some action
       | Error detail ->
         Log.Keeper.warn ~keeper_name
           "Fleet diagnostic recommendation unavailable: %s" detail;
         None)
     |> Operator_digest_types.dedup_recommendations
     |> List.map (Operator_digest_types.recommended_action_to_yojson ~actor:"fleet_fsm"))
;;
