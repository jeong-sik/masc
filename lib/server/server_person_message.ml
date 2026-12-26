let operation_source ~thread_id ~(principal : Authz_types.Principal.t) ~person =
  let open Result.Syntax in
  let* continuation_channel = Keeper_continuation_channel.dashboard ~thread_id in
  Server_keeper_chat_operation_input.source_encoder_of_person person
    ~submitted_by:(Auth_gate.actor_of_principal principal) ~thread_id ~continuation_channel
    ~surface:(Surface_ref.Dashboard { session_id = None })
    ~channel:"" ~channel_user_id:"" ~channel_user_name:"" ~channel_workspace_id:""
    ~conversation_id:None ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
    ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append
;;

let operation_input ~text =
  Keeper_chat_operation_payload.input_to_json ~message:text ~user_blocks:[]
    ~turn_instructions:None ~surface_context:None ~attachments:[]
;;

let submit ~state ~keeper_name ~principal ~pat_binding ~operation_id ~text =
  let open Result.Syntax in
  let base_path = (Mcp_server.workspace_config state).base_path in
  let* person =
    Server_keeper_chat_operation_input.dashboard_person ~keeper_name ~principal ~pat_binding
      Server_keeper_chat_request.Route_speaker
    |> Result.map_error (fun refusal -> `Caller refusal)
  in
  let* source =
    operation_source ~thread_id:(Ag_ui.keeper_thread_id keeper_name) ~principal ~person
    |> Result.map_error (fun detail -> `Input detail)
  in
  let* () =
    Server_routes_http_keeper_stream.admit_to_unstarted_keeper ~state ~base_path ~keeper_name operation_id
  in
  Keeper_owner_registry.submit_operation ~base_path ~keeper_name ~operation_id ~source
    ~input:(operation_input ~text)
  |> Result.map_error (fun error -> `Owner error)
;;
