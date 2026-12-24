let surface_target ~config ~meta ~continuation_channel ~args action =
  let open Result.Syntax in
  match action with
  | `Post ->
    Keeper_surface_post_tool.with_surface_post ~reject:Result.error
      ~resolved:(fun target _ -> Ok (`Target target))
      ~config ~meta ?continuation_channel ~args ()
  | `Reaction ->
    let* reaction = Keeper_surface_react_tool.resolve_reaction ~meta ~continuation_channel ~args in
    (match reaction with
     | Keeper_surface_reaction.Discord { channel_id; _ } ->
       let channel_id = Discord_rest_client.snowflake_to_string channel_id in
       Ok (`Target (Keeper_surface_post.To_discord { channel_id }))
     | Keeper_surface_reaction.Slack { channel_id; message_ts; _ } ->
       Ok (`Slack_message (channel_id, message_ts)))
  | `Slack_session ->
    let* control = Keeper_surface_slack_session_tool.resolve_slack_session ~config ~meta ~continuation_channel ~args in
    Ok (`Target (Keeper_surface_post.To_slack
      { channel_id = control.channel_id; thread_ts = Some control.thread_ts; blocks = None }))
;;
