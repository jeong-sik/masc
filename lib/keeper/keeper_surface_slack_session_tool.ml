open Keeper_meta_contract

let slack_stream_disposition = function
  | Slack_chat_stream.Not_in_streaming_state
  | Slack_chat_stream.Stopped_by_user
  | Slack_chat_stream.Streaming_mode_mismatch
  | Slack_chat_stream.Rate_limited _
  | Slack_chat_stream.Rejected _ ->
    Tool_result.Proven_pre_effect
  | Slack_chat_stream.Server_error _ -> Tool_result.Effect_outcome_unknown
  | Slack_chat_stream.Transport error -> Keeper_chat_slack_post.effect_disposition error
;;

let slack_session_thread_ts ?continuation_channel ~channel_id requested =
  match requested with
  | Some thread_ts ->
    let trimmed = String.trim thread_ts in
    if String.equal trimmed "" then Error "thread_ts must not be empty"
    else Ok trimmed
  | None ->
    (match continuation_channel with
     | Some
         (Keeper_continuation_channel.Slack
            { channel_id = cont_channel_id; thread_ts = Some cont_thread_ts; _ })
       when String.equal cont_channel_id channel_id
            && not (String.equal (String.trim cont_thread_ts) "") ->
       Ok cont_thread_ts
     | Some
         ( Keeper_continuation_channel.Slack _
         | Keeper_continuation_channel.Dashboard _
         | Keeper_continuation_channel.Discord _
         | Keeper_continuation_channel.Telegram _
         | Keeper_continuation_channel.Imessage _
         | Keeper_continuation_channel.Gate _
         | Keeper_continuation_channel.Keeper _
         | Keeper_continuation_channel.Unrouted _ )
     | None ->
       Error
         "thread_ts is required when not acting on the active Slack session thread")
;;

let default_slack_session_exec ~authorize ~token (control : Keeper_surface_slack_session.session_control) =
  let clock = Eio_context.get_clock_opt () in
  match control.action with
  | Keeper_surface_slack_session.Rename { title } ->
    Slack_chat_stream.rename_session ~authorize ?clock ~wait:Slack_chat_stream.Wait_once
      ~token ~channel_id:control.channel_id ~thread_ts:control.thread_ts ~title ()
  | Keeper_surface_slack_session.Close ->
    Slack_chat_stream.set_session_status ~authorize ?clock ~wait:Slack_chat_stream.Wait_once
      ~token ~channel_id:control.channel_id ~thread_ts:control.thread_ts
      ~status:Slack_chat_stream.Session_closed ()
;;

let replay_connector_slack_session_impl
      ~config
      ~(meta : keeper_meta)
      ~release_post
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ?exec
      (control : Keeper_surface_slack_session.session_control)
  =
  let fail ~class_ ~effect_disposition message =
    Keeper_tool_execution.failure
      ~class_
      ~effect_disposition
      (Keeper_surface_post.error_json message)
  in
  let conversation =
    Keeper_surface_post.To_slack
      { channel_id = control.channel_id; thread_ts = Some control.thread_ts; blocks = None }
  in
  Keeper_external_gate.with_prepared_gate_execution
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:Keeper_gate.connector_slack_session_gate_operation
    ~effect_kind:(Keeper_tool_effect.post_effect ~continuation:continuation_channel conversation)
    ~destination:
      (Keeper_call_destination.slack ~keeper_name:meta.name ~channel_id:control.channel_id)
    ~input:(Keeper_surface_slack_session.gate_input control)
    ~call_summary:(Some (Keeper_surface_slack_session.call_summary control))
  @@ fun () ->
  (* Re-check reachability after Gate approval so a Keeper whose own app
     closed while approval waited makes no Slack session change. *)
  let open Result.Syntax in
  let* (_ : string) =
    Keeper_surface_channel.slack_reaction_channel ~meta ?continuation_channel (Some control.channel_id)
    |> Result.map_error Keeper_surface_channel.channel_selection_refusal
  in
  let+ () =
    (* A title is text the person sees. Closing writes none. *)
    match control.action with
    | Keeper_surface_slack_session.Close -> Ok ()
    | Keeper_surface_slack_session.Rename { title } ->
      Keeper_surface_answer_cable.release_text ~release_post
        (Keeper_surface_answer_cable.conversation_in_hand ~continuation_channel conversation)
        ~text:title ~parts:[]
  in
  fun (_ : Keeper_gate.authorization_source) ->
    (match Slack_apps.bot_token_for ~keeper_name:meta.name with
     | Error token_error ->
       fail
         ~class_:Tool_result.Runtime_failure
         ~effect_disposition:Tool_result.Proven_pre_effect
         ("slack session control failed: no Slack bot token: "
          ^ Slack_app.token_error_to_string token_error)
     | Ok token ->
       let exec =
         match exec with
         | Some send -> send
         | None ->
           default_slack_session_exec
             ~authorize:(Keeper_surface_channel.authorize_slack_tool ~check:Slack_sender_access.authorize_action
                              ~keeper:meta.name ~token ~continuation_channel)
       in
       let send () = exec ~token control in
       let result =
         match control.action with
         | Keeper_surface_slack_session.Close ->
           Slack_session_turn.close ~keeper_name:meta.name ~token
             ~channel_id:control.channel_id ~thread_ts:control.thread_ts send
         | Keeper_surface_slack_session.Rename _ -> send ()
       in
       (match result with
        | Ok () ->
          Keeper_tool_execution.success
            (Keeper_surface_slack_session.result_json control)
        | Error stream_error ->
          let detail = Slack_chat_stream.keeper_reason stream_error in
          fail
            ~class_:Tool_result.Runtime_failure
            ~effect_disposition:(slack_stream_disposition stream_error)
            ("slack session control failed: " ^ detail)))
;;

let replay_connector_slack_session_with_outcome
      ~config
      ~meta
      ~release_post
      ?continuation_channel
      ?gate_context
      ?gate_grant
      control
  =
  replay_connector_slack_session_impl
    ~config
    ~meta
    ~release_post
    ?continuation_channel
    ?gate_context
    ?gate_grant
    control
;;

let resolve_slack_session ~config ~(meta : keeper_meta) ~continuation_channel ~args =
  let refuse ~class_ message =
    Error (Keeper_tool_execution.failure ~class_
             ~effect_disposition:Tool_result.Proven_pre_effect
             (Keeper_surface_post.error_json message))
  in
  let redact_action = function
    | Keeper_surface_slack_session.Close -> Ok Keeper_surface_slack_session.Close
    | Keeper_surface_slack_session.Rename { title } ->
      let redaction =
        Keeper_secret_redaction.snapshot
          ~base_path:config.Workspace.base_path
          ~keeper_name:meta.name
      in
      Result.map
        (fun title -> Keeper_surface_slack_session.Rename { title })
        (Keeper_surface_slack_session.normalize_title
           (Keeper_secret_redaction.redact_text redaction title))
  in
  match Keeper_surface_slack_session.request_of_args args with
  | Error message -> refuse ~class_:Tool_result.Policy_rejection message
  | Ok { Keeper_surface_slack_session.channel_id; thread_ts; action } ->
    (match
       ( redact_action action
       , Keeper_surface_channel.slack_reaction_channel ~meta ?continuation_channel channel_id )
     with
     | Error message, _ -> refuse ~class_:Tool_result.Policy_rejection message
     | Ok _, Error selection_error -> Error (Keeper_surface_channel.channel_selection_refusal selection_error)
     | Ok action, Ok channel_id ->
       (match slack_session_thread_ts ?continuation_channel ~channel_id thread_ts with
        | Error message -> refuse ~class_:Tool_result.Policy_rejection message
        | Ok thread_ts ->
          (* A title is text the person sees; closing writes none. *)
          let taken =
            match action with
            | Keeper_surface_slack_session.Close -> Ok ()
            | Keeper_surface_slack_session.Rename { title = (_ : string) } ->
              Keeper_surface_answer_cable.channel_takes_text ~meta ~continuation_channel
                (Keeper_surface_post.To_slack
                   { channel_id; thread_ts = Some thread_ts; blocks = None })
          in
          Result.map
            (fun () -> { Keeper_surface_slack_session.channel_id; thread_ts; action })
            taken))
;;

let handle_surface_slack_session_with_outcome ~config ~meta ~release_post
      ?continuation_channel ?gate_context ?gate_grant ~args () =
  match resolve_slack_session ~config ~meta ~continuation_channel ~args with
  | Error refusal -> refusal
  | Ok control ->
    replay_connector_slack_session_with_outcome ~config ~meta ~release_post
      ?continuation_channel ?gate_context ?gate_grant control
;;

module For_testing = struct
  let replay_connector_slack_session_with_exec
        ~config
        ~meta
        ?(release_post = fun _ ~draft:_ -> Ok ())
        ?continuation_channel
        ~exec
        control
    =
    replay_connector_slack_session_impl
      ~config
      ~meta
      ~release_post
      ?continuation_channel
      ~exec
      control
  ;;
end
