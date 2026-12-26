open Keeper_meta_contract

(* Both reactions and session controls carry the REST client's evidence
   when the transport fails, including a veto before a send or a retry. *)
let slack_reaction_disposition = function
  | Slack_rest_client.Rate_limited _ | Slack_rest_client.Rejected _ ->
    Tool_result.Proven_pre_effect
  | Slack_rest_client.Server_error _ -> Tool_result.Effect_outcome_unknown
  | Slack_rest_client.Transport error -> Keeper_chat_slack_post.effect_disposition error
;;

let discord_react ~authorize ~channel_id ~message_id ~emoji =
  Channel_gate_discord_state.add_reaction ~authorize ?clock:(Eio_context.get_clock_opt ())
    ~channel_id ~message_id ~emoji ()
;;

let reaction_effect ~base_path ~keeper_name ~continuation = function
  | Keeper_surface_reaction.Discord { channel_id; message_id = _; emoji = _ } ->
    Keeper_tool_effect.post_effect ~continuation
      (Keeper_surface_post.To_discord
         { channel_id = Discord_rest_client.snowflake_to_string channel_id })
  | Keeper_surface_reaction.Slack { channel_id; message_ts; emoji = _ } ->
    Keeper_tool_effect.slack_reaction_effect ~base_path ~keeper_name ~continuation
      ~channel_id ~message_ts
;;

let reaction_destination ~base_path ~keeper_name = function
  | Keeper_surface_reaction.Discord { channel_id; message_id = _; emoji = _ } ->
    Keeper_call_destination.discord ~base_path
      ~channel_id:(Discord_rest_client.snowflake_to_string channel_id)
  | Keeper_surface_reaction.Slack { channel_id; message_ts = _; emoji = _ } ->
    Keeper_call_destination.slack ~keeper_name ~channel_id
;;

(* Both entry points capture the conversation's parent before the Gate. A
   retry must check that same route even if the gateway registry changes. *)
let replay_connector_reaction
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~discord_react
      (reaction : Keeper_surface_reaction.reaction)
  =
  let fail ~class_ ~effect_disposition message =
    Keeper_tool_execution.failure
      ~class_
      ~effect_disposition
      (Keeper_surface_post.error_json message)
  in
  Keeper_external_gate.with_external_gate_execution
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:Keeper_gate.connector_reaction_gate_operation
    ~effect_kind:
      (reaction_effect ~base_path:config.Workspace.base_path ~keeper_name:meta.name
         ~continuation:continuation_channel reaction)
    ~destination:
      (reaction_destination ~base_path:config.Workspace.base_path ~keeper_name:meta.name
         reaction)
    ~input:(Keeper_surface_reaction.gate_input reaction)
    ~call_summary:(Some (Keeper_surface_reaction.call_summary reaction))
  @@ fun _ ->
  (* The binding is read again after approval: a channel unbound while the
     approval waited gets no reaction. *)
  match reaction with
  | Keeper_surface_reaction.Discord { channel_id; message_id; emoji } ->
    let requested = Discord_rest_client.snowflake_to_string channel_id in
    (match Keeper_surface_channel.discord_reaction_channel ~meta ?continuation_channel (Some requested) with
     | Error selection_error -> Keeper_surface_channel.channel_selection_refusal selection_error
     | Ok (_ : string) ->
       (match
          discord_react
            ~authorize:(Keeper_surface_channel.discord_recipient ~base_path:config.Workspace.base_path
              ~keeper_name:meta.name ~continuation_channel ~channel_id:requested)
            ~channel_id
            ~message_id
            ~emoji
        with
        | Ok () ->
          Keeper_tool_execution.success (Keeper_surface_reaction.result_json reaction)
        | Error send_error ->
          let detail =
            Format.asprintf "%a" Channel_gate_discord_state.pp_send_error send_error
          in
          fail
            ~class_:Tool_result.Runtime_failure
            ~effect_disposition:(Keeper_surface_call.discord_single_request_disposition send_error)
            ("discord reaction failed: " ^ detail)))
  | Keeper_surface_reaction.Slack { channel_id; message_ts; emoji } ->
    (match Keeper_surface_channel.slack_reaction_channel ~meta ?continuation_channel (Some channel_id) with
     | Error selection_error -> Keeper_surface_channel.channel_selection_refusal selection_error
     | Ok (_ : string) ->
       (match Slack_apps.bot_token_for ~keeper_name:meta.name with
        | Error token_error ->
          fail
            ~class_:Tool_result.Runtime_failure
            ~effect_disposition:Tool_result.Proven_pre_effect
            ("slack reaction failed: no Slack bot token: "
             ^ Slack_app.token_error_to_string token_error)
        | Ok token ->
          (match
             Slack_rest_client.add_reaction
               ~authorize:(Keeper_surface_channel.authorize_slack_tool ~check:Slack_sender_access.authorize_action
                              ~keeper:meta.name ~token ~continuation_channel)
               ?clock:(Eio_context.get_clock_opt ())
               ~token
               ~channel_id
               ~timestamp:message_ts
               ~name:emoji
               ()
           with
           | Ok
               (Slack_rest_client.Reaction_added
               | Slack_rest_client.Reaction_already_present) ->
             Keeper_tool_execution.success (Keeper_surface_reaction.result_json reaction)
           | Error reaction_error ->
             let detail = Slack_rest_client.add_reaction_error_reason reaction_error in
             fail
               ~class_:Tool_result.Runtime_failure
               ~effect_disposition:(slack_reaction_disposition reaction_error)
               ("slack reaction failed: " ^ detail))))
;;

let replay_connector_reaction_with_sender
      ~config ~meta ?continuation_channel ?gate_context ?gate_grant ~discord_react reaction =
  let continuation_channel = match reaction with
    | Keeper_surface_reaction.Discord _ ->
      Option.map Keeper_surface_channel.normalize_discord_continuation_channel continuation_channel
    | Keeper_surface_reaction.Slack _ -> continuation_channel
  in
  replay_connector_reaction ~config ~meta ?continuation_channel ?gate_context ?gate_grant
    ~discord_react reaction
;;

let replay_connector_reaction_with_outcome =
  replay_connector_reaction_with_sender ~discord_react
;;

let resolve_reaction ~meta ~continuation_channel ~args =
  let refuse message =
    Error (Keeper_tool_execution.failure ~class_:Tool_result.Policy_rejection
             ~effect_disposition:Tool_result.Proven_pre_effect
             (Keeper_surface_post.error_json message))
  in
  match Keeper_surface_reaction.request_of_args args with
  | Error message -> refuse message
  | Ok (Keeper_surface_reaction.Discord_request { channel_id; message_id; emoji }) ->
    let continuation_channel = Option.map Keeper_surface_channel.normalize_discord_continuation_channel continuation_channel in
    (match Keeper_surface_channel.discord_reaction_channel ~meta ?continuation_channel channel_id with
     | Error selection_error -> Error (Keeper_surface_channel.channel_selection_refusal selection_error)
     | Ok channel_id ->
       (match Discord_rest_client.snowflake_of_string channel_id with
        | Error message -> refuse ("channel_id: " ^ message)
        | Ok channel_id ->
          Ok (Keeper_surface_reaction.Discord { channel_id; message_id; emoji })))
  | Ok (Keeper_surface_reaction.Slack_request { channel_id; message_ts; emoji }) ->
    (match Keeper_surface_channel.slack_reaction_channel ~meta ?continuation_channel channel_id with
     | Error selection_error -> Error (Keeper_surface_channel.channel_selection_refusal selection_error)
     | Ok channel_id ->
       Ok (Keeper_surface_reaction.Slack { channel_id; message_ts; emoji }))
;;

let handle_surface_react_with_outcome ~config ~meta ?continuation_channel
      ?gate_context ?gate_grant ~args () =
  match resolve_reaction ~meta ~continuation_channel ~args with
  | Error refusal -> refusal
  | Ok reaction ->
    replay_connector_reaction_with_outcome ~config ~meta ?continuation_channel
      ?gate_context ?gate_grant reaction
;;
