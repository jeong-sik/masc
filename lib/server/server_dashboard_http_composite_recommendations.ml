open Server_dashboard_http_composite_claims

let composite_recommended_actions_json ~keeper_name ~attention =
  let reason = Option.value ~default:"runtime_attention" attention.cra_reason in
  (* Neither action takes a payload field, and an operator action refuses one
     it does not take. What was observed stands beside this list in the same
     answer. *)
  let make action severity action_reason : Operator_digest_types.recommended_action =
    { action
    ; target_id = Some keeper_name
    ; severity
    ; reason = action_reason
    ; suggested_payload = `Assoc []
    }
  in
  (* Sending a message invokes another turn. None of these observations
     authorizes a diagnostic turn, including a broken configuration. *)
  let probe = make Operator_action_catalog.Keeper_probe Operator_digest_types.Sev_warn in
  let recover = make Operator_action_catalog.Keeper_recover Operator_digest_types.Sev_bad in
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
