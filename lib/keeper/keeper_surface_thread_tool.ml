open Keeper_meta_contract

(* The channel a thread starts in: the one asked for, else the channel of the
   conversation in hand, else the only bound one. A thread starts from a message
   in a channel, never inside another thread. *)
let discord_thread_start_channel ~meta ?continuation_channel requested =
  let conversation_channel, conversation_thread =
    match Option.map Keeper_surface_channel.normalize_discord_continuation_channel continuation_channel with
    | Some
        (Keeper_continuation_channel.Discord { channel_id; parent_channel_id; _ }) ->
      Some channel_id, Option.map (fun _ -> channel_id) parent_channel_id
    | Some
        ( Keeper_continuation_channel.Dashboard _
        | Keeper_continuation_channel.Slack _
        | Keeper_continuation_channel.Telegram _
        | Keeper_continuation_channel.Imessage _
        | Keeper_continuation_channel.Gate _
        | Keeper_continuation_channel.Keeper _
        | Keeper_continuation_channel.Unrouted _ )
    | None -> None, None
  in
  let target =
    match requested with
    | Some _ -> requested
    | None -> conversation_channel
  in
  match target with
  | Some channel_id
    when Option.equal String.equal conversation_thread (Some channel_id)
         || Option.is_some
              (Channel_gate_discord_state.parent_channel_of_thread ~channel_id) ->
    Error
      (Keeper_surface_channel.Invalid_channel_request
         (Printf.sprintf
            "channel_id %S is a thread; a thread cannot start inside a thread"
            channel_id))
  | Some _ | None -> Keeper_surface_channel.discord_bound_channel_of ~meta target
;;

let replay_connector_thread_with_outcome
      ~config
      ~(meta : keeper_meta)
      ~release_post
      ?continuation_channel
      ?gate_context
      ?gate_grant
      (thread : Keeper_surface_thread.thread)
  =
  let fail ~class_ ~effect_disposition message =
    Keeper_tool_execution.failure
      ~class_
      ~effect_disposition
      (Keeper_surface_post.error_json message)
  in
  Keeper_external_gate.with_prepared_gate_execution
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:Keeper_gate.connector_thread_gate_operation
    ~effect_kind:Keeper_tool_effect_vocabulary.starts_thread
    ~destination:
      (Keeper_call_destination.discord
         ~base_path:config.Workspace.base_path
         ~channel_id:(Discord_rest_client.snowflake_to_string thread.channel_id))
    ~input:(Keeper_surface_thread.gate_input thread)
    ~call_summary:(Some (Keeper_surface_thread.call_summary thread))
  @@ fun () ->
  (* The binding is read again after approval: a channel unbound while the
     approval waited gets no thread. *)
  let channel_id = Discord_rest_client.snowflake_to_string thread.channel_id in
  let open Result.Syntax in
  let* (_ : string) =
    discord_thread_start_channel ~meta ?continuation_channel (Some channel_id)
    |> Result.map_error Keeper_surface_channel.channel_selection_refusal
  in
  (* Everyone in the channel reads the name. *)
  let+ () =
    Keeper_surface_answer_cable.release_text ~release_post
      (Keeper_surface_answer_cable.conversation_in_hand ~continuation_channel
         (Keeper_surface_post.To_discord { channel_id }))
      ~text:(Discord_rest_client.thread_name_to_string thread.name) ~parts:[]
  in
  fun (_ : Keeper_gate.authorization_source) ->
    let authorize () =
      let* () = Keeper_surface_channel.discord_recipient ~base_path:config.Workspace.base_path ~keeper_name:meta.name
          ~continuation_channel ~channel_id () in
      Discord_rest_client.permission (not (Channel_gate_discord_state.is_known_thread ~channel_id))
    in
    (match
       Channel_gate_discord_state.start_thread ~authorize
         ?clock:(Eio_context.get_clock_opt ())
         ~channel_id:thread.channel_id
         ~message_id:thread.message_id
         ~name:thread.name
         ()
     with
     | Ok thread_id ->
       Keeper_tool_execution.success (Keeper_surface_thread.result_json thread ~thread_id)
     | Error send_error ->
       let detail =
         Format.asprintf "%a" Channel_gate_discord_state.pp_send_error send_error
       in
       fail
         ~class_:Tool_result.Runtime_failure
         ~effect_disposition:(Keeper_surface_call.discord_single_request_disposition send_error)
         ("discord thread start failed: " ^ detail))
;;

let handle_surface_start_thread_with_outcome
      ~config
      ~(meta : keeper_meta)
      ~release_post
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~args
      ()
  =
  let refuse ~class_ message =
    Keeper_tool_execution.failure
      ~class_
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json message)
  in
  (* The name reaches Discord and the approval record, so secrets are masked
     before the Gate input is built, as for post content. *)
  let redacted_name name =
    let redaction =
      Keeper_secret_redaction.snapshot
        ~base_path:config.Workspace.base_path
        ~keeper_name:meta.name
    in
    Discord_rest_client.thread_name_of_string
      (Keeper_secret_redaction.redact_text
         redaction
         (Discord_rest_client.thread_name_to_string name))
  in
  match Keeper_surface_thread.request_of_args args with
  | Error message -> refuse ~class_:Tool_result.Policy_rejection message
  | Ok { Keeper_surface_thread.channel_id; message_id; name } ->
    (match
       ( redacted_name name
       , discord_thread_start_channel ~meta ?continuation_channel channel_id )
     with
     | Error message, _ -> refuse ~class_:Tool_result.Policy_rejection message
     | Ok _, Error selection_error -> Keeper_surface_channel.channel_selection_refusal selection_error
     | Ok name, Ok channel_id ->
       (match Discord_rest_client.snowflake_of_string channel_id with
        | Error message ->
          refuse ~class_:Tool_result.Policy_rejection ("channel_id: " ^ message)
        | Ok channel_id ->
          replay_connector_thread_with_outcome
            ~config
            ~meta
            ~release_post
            ?continuation_channel
            ?gate_context
            ?gate_grant
            { Keeper_surface_thread.channel_id; message_id; name }))
;;
