let await ~keeper_name ~channel_id ~direct_messages_team_id =
  let shared_target () =
    let conversation =
      Option.map (fun _ -> Slack_gateway_state.Direct_message) direct_messages_team_id
    in
    Channel_gate_slack_state.resolve_keeper_result
      ~channel_id ~conversation ~team_id:direct_messages_team_id
    |> Result.map (Option.map
         (fun (row : Channel_gate_slack_state.keeper_binding_resolution) -> row.keeper_name))
  in
  Slack_apps.await_delivery_token ~keeper_name ~shared_target
;;
