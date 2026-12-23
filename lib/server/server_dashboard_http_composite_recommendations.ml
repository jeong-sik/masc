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

let composite_recommended_actions_json ~keeper_name ~snapshot ~execution ~attention =
  let execution =
    match attention.cra_blocker_source with
    | Some (Registry_failure | Turn_decision | Turn_read_failure _ | Runtime_fault _) -> `Null
    | Some Execution_receipt | None -> if attention.cra_execution_current then execution else `Null
  in
  let reason = Option.value ~default:"runtime_attention" attention.cra_reason in
  let make action severity kind action_reason : Operator_digest_types.recommended_action =
    let suggested_payload = fleet_fsm_action_payload ~keeper_name ~kind ~reason ~snapshot ~execution in
    { action; target_id = Some keeper_name; severity; reason = action_reason; suggested_payload }
  in
  (* Sending a message invokes another turn. None of these observations
     authorizes a diagnostic turn, including a broken configuration. *)
  let probe = make Operator_action_catalog.Keeper_probe Operator_digest_types.Sev_warn "probe" in
  let recover = make Operator_action_catalog.Keeper_recover Operator_digest_types.Sev_bad "recover" in
  let actions =
    match attention.cra_response with
    | No_response -> []
    | Inspect_effect -> [ probe Keeper_turn_disposition.effect_review_action ]
    | Inspect_operator_action -> [ probe reason ]
    | Inspect_setup -> [ probe ("Inspect configuration and authorization: " ^ reason) ]
    | Inspect_stop -> [ probe ("Inspect Keeper shutdown: " ^ reason) ]
    | Inspect_idle -> [ probe ("Check pending work and skip reasons: " ^ reason) ]
    | Inspect_mismatch -> [ probe ("Refresh the Keeper lifecycle: " ^ reason) ]
    | Inspect_stall ->
      [ probe ("Inspect the Keeper crash: " ^ reason)
      ; recover ("Request recovery after the Keeper crash: " ^ reason)
      ]
  in
  `List
    (actions
     |> Operator_digest_types.dedup_recommendations
     |> List.map (Operator_digest_types.recommended_action_to_yojson ~actor:"fleet_fsm"))
;;
