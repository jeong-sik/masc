(* POST /api/v1/ag-ui/keepers/:keeper: one AG-UI 1.0 RunAgentInput run for a
   Keeper (RFC-agui-1-0-conformance D3). The Keeper's conversation is masc's:
   the run reads the client's last user message and answers with
   MESSAGES_SNAPSHOT built from the transcript rows. *)

module Server_keeper_chat_live_sinks = Server_keeper_chat_live_sinks
module Server_keeper_chat_request = Server_keeper_chat_request
module Server_keeper_chat_operation_input = Server_keeper_chat_operation_input
module Server_keeper_chat_operation_runner = Server_keeper_chat_operation_runner
module Server_routes_http_keeper_stream = Server_routes_http_keeper_stream
module Wire = Keeper_chat_wire.Keeper_chat_wire_t

let path_prefix = "/api/v1/ag-ui/keepers/"

(* The newest transcript rows one MESSAGES_SNAPSHOT carries. A 1.0 client
   replaces its messages with the snapshot, so it drops what came before;
   every run sends them again. *)
let snapshot_rows = 100

let keeper_of_path path =
  if not (String.starts_with ~prefix:path_prefix path)
  then None
  else (
    let name =
      String.sub path (String.length path_prefix) (String.length path - String.length path_prefix)
    in
    if Keeper_config.validate_name name then Some name else None)
;;

type item =
  | Live of Ag_ui.event
  | Run_end of Server_keeper_chat_operation_runner.run_close

type mode =
  | Live_frames
  | Settled_rows of (unit -> Ag_ui.event list)

(* What a frame is to an external 1.0 client. [Thinking] frames are the ones
   RFC D3 「reasoning」 keeps from this route: REASONING_*,
   masc.KEEPER_THINKING_SNAPSHOT (thinking text) and
   masc.KEEPER_THINKING_SIGNATURE_DELTA (its signature's size). A content
   block or activity CUSTOM that names a thinking block carries no text and
   passes. [Own] frames are ones this response writes itself, so a frame of
   that kind from the live sink is not sent. *)
type frame_kind =
  | Pass
  | Thinking
  | Own
  | End

let frame_kind (event : Ag_ui.event) =
  match (event :> Wire.frame) with
  | Run_finished _ | Run_error _ -> End
  | Run_started _ | Messages_snapshot _ -> Own
  | Reasoning_start _ | Reasoning_message_start _ | Reasoning_message_content _
  | Reasoning_message_end _ | Reasoning_end _ -> Thinking
  | Text_message_start _ | Text_message_content _ | Text_message_end _
  | Tool_call_start _ | Tool_call_args _ | Tool_call_end _ -> Pass
  | Custom { name; _ } ->
    (match name with
     | Keeper_thinking_snapshot | Keeper_thinking_signature_delta -> Thinking
     | Keeper_turn_started | Keeper_turn_finished | Keeper_turn_failed | Keeper_connected
     | Keeper_runtime_attempt_started | Keeper_provider_retry | Keeper_stream_message_start
     | Keeper_stream_message_delta | Keeper_stream_message_stop | Keeper_stream_ping
     | Keeper_content_block_start | Keeper_content_block_stop | Keeper_model_content_activity
     | Keeper_media_delta | Keeper_attachment | Keeper_stream_protocol_error
     | Keeper_chat_batch_bound | Keeper_continuation_checkpoint
     | Keeper_external_effect_completed | Keeper_reply_details
     | Keeper_tool_approval_requested | Keeper_tool_approval_settled | Keeper_tool_call_admitted
     | Keeper_tool_call_args_replaced | Keeper_tool_result_ready
     | Keeper_tool_transcript_committed | Keeper_native_tool_start | Keeper_native_tool_end
     | Keeper_native_tool_progress | Masc_event -> Pass
     | Keeper_input_part_skipped | Keeper_restore_failed -> Own)
;;

let sse events = String.concat "" (List.map (fun event -> Ag_ui.chat_event_to_sse event) events)

let passed events =
  List.filter
    (fun event ->
      match frame_kind event with
      | Pass -> true
      | Thinking | Own | End -> false)
    events
;;

(* A response that made its operation sends the live frames; one that
   attached to an operation already there sends the rows once it settles
   (RFC D3 「이벤트 순서」). The run's end names the client's runId. *)
let step ~run_id mode item : Server_sse_pump.step =
  let ending run_end = Ag_ui.with_run_id ~run_id run_end in
  match mode, item with
  | Live_frames, Live event ->
    (match frame_kind event with
     | Pass -> Send (sse [ event ])
     | Thinking | Own -> Skip
     | End -> Send_last (sse [ ending event ]))
  | Live_frames, Run_end { item_ends; run_end } ->
    (* The heartbeat's end. An item the client never saw opened gets no end. *)
    Send_last (sse (passed item_ends @ [ ending run_end ]))
  | Settled_rows rows, Live event ->
    (match frame_kind event with
     | End -> Send_last (sse (rows () @ [ ending event ]))
     | Pass | Thinking | Own -> Skip)
  | Settled_rows rows, Run_end { run_end; item_ends = _ } ->
    (* The client saw no item of this run, so none is ended. *)
    Send_last (sse (rows () @ [ ending run_end ]))
;;

(* This operation's user row in [rows]: the accepted user slot of its
   delivery key. *)
let holds_user_row ~delivery_key (rows : Keeper_chat_store.chat_message list) =
  List.exists
    (fun (row : Keeper_chat_store.chat_message) ->
      match row.delivery_provenance with
      | None -> false
      | Some { delivery_key = key; transcript_slot } ->
        Keeper_chat_delivery_identity.delivery_key_equal key delivery_key
        &&
        (match transcript_slot with
         | Accepted_user -> true
         | Tool_call _ | Tool_delivery _ | Terminal_result | Settled_failure | Approval_request
         | Approval_resolution | Approval_replay | Approval_replay_correction
         | Approval_continuation | Autonomous_input_binding _ -> false))
    rows
;;

(* The user message of a run's operation, sent under the operation id until
   its row is written (RFC D3 「snapshot 의 id」). *)
type pending_user =
  { operation_id : Keeper_chat_operation.Operation_id.t
  ; text : string
  }

(* The newest [snapshot_rows] rows as messages, and the operation's user
   message when it has no row yet. The index is asked before the page is
   read. The store adds a row and its index entry under one lock, so a row
   the index did not hold then is either in the page or not written yet, and
   the message comes from one of them. A row the index holds but the page
   does not, one older than the window, is left out. *)
let snapshot ~base_path ~keeper_name pending =
  let open Result.Syntax in
  let* unwritten =
    match pending with
    | None -> Ok None
    | Some { operation_id; text } ->
      let id = Keeper_chat_operation.Operation_id.to_string operation_id in
      let* request_id = Keeper_chat_delivery_identity.Request_id.of_string id in
      let delivery_key = Keeper_chat_delivery_identity.Operation request_id in
      let* written =
        Keeper_chat_store.accepted_user_row_id ~base_dir:base_path ~keeper_name ~delivery_key
      in
      (match written with
       | Some (_ : string) -> Ok None
       | None -> Ok (Some (delivery_key, Ag_ui.User_message { id; content = text })))
  in
  let* page =
    Keeper_chat_store.load_history_page_result ~base_dir:base_path ~keeper_name
      ~max_total:snapshot_rows ()
    |> Result.map_error Keeper_chat_history_page.error_to_string
  in
  let rows = page.history_messages in
  let user =
    match unwritten with
    | None -> []
    | Some (delivery_key, message) -> if holds_user_row ~delivery_key rows then [] else [ message ]
  in
  Ok (Ag_ui.messages_snapshot (Server_keeper_chat_snapshot.messages_of_rows rows @ user))
;;

(* The snapshot frame, or masc.KEEPER_RESTORE_FAILED when the rows cannot be
   read: the client then keeps the messages it has. *)
let restore_frames ~base_path ~keeper_name ~thread_id ~run_id ~incident_id pending =
  match snapshot ~base_path ~keeper_name pending with
  | Ok frame -> [ frame ]
  | Error detail ->
    let public = Server_keeper_chat_public_error.make ~incident_id Store_unreadable in
    Log.Keeper.warn ~keeper_name "agui_run_restore incident_id=%s code=%s detail=%s"
      public.incident_id public.code detail;
    [ Ag_ui.restore_failed ~thread_id ~run_id
        { message = public.message; code = public.code; incident_id = public.incident_id }
    ]
;;

let part_type : Ag_ui_run_input.part_kind -> string = function
  | Image -> "image"
  | Audio -> "audio"
  | Video -> "video"
  | Document -> "document"
  | Unknown_part part_type -> part_type
;;

(* masc.KEEPER_INPUT_PART_SKIPPED when the message had parts the run did
   not read. *)
let skipped_notice ~thread_id ~run_id ~message_id (skipped : Ag_ui_run_input.skipped_part list) =
  match List.map (fun ({ index; kind } : Ag_ui_run_input.skipped_part) ->
          ({ index; part_type = part_type kind } : Wire.skipped_input_part)) skipped with
  | [] -> []
  | first :: rest -> [ Ag_ui.input_part_skipped ~thread_id ~run_id ~message_id (first, rest) ]
;;

let warn_protocol ~keeper_name (protocol : Ag_ui_run_input.protocol) =
  match protocol with
  | Exact -> ()
  | Unstated -> Log.Keeper.warn ~keeper_name "agui_run protocolVersion absent; answering as %s" Ag_ui.protocol_version
  | Other_minor raw | Unreadable raw ->
    Log.Keeper.warn ~keeper_name "agui_run protocolVersion %S; answering as %s" raw
      Ag_ui.protocol_version
;;

let error_json message = `Assoc [ "error", `Assoc [ "message", `String message ] ]

let respond_sse ~sw ~clock ?idle request reqd =
  Server_sse_response.respond ~sw ~clock
    ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s ?idle reqd
    (Httpun.Response.create ~headers:(Server_routes_http_keeper_stream.keeper_chat_stream_request_headers request) `OK)
;;

(* [sw] lives as long as the server, so a failure of one response is logged
   here instead of failing it. *)
let fork_response ~sw ~keeper_name ~run_id response f =
  Eio.Fiber.fork ~sw (fun () ->
    match
      Eio.Switch.run (fun stream_sw ->
        Eio.Switch.on_release stream_sw (fun () -> Server_sse_response.close response);
        f stream_sw)
    with
    | () -> ()
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn ->
      Log.Keeper.warn ~keeper_name "agui run stream failed run=%s: %s" run_id
        (Printexc.to_string exn))
;;

let send_all response events =
  ignore (Server_sse_response.send response (sse events) : Server_sse_response.outcome)
;;

(* No user message, or one with no text: no turn, and the run closes with
   the conversation as masc has it (RFC D3 「입력 해석」). *)
let close_without_turn ~sw ~clock ~state ~keeper_name ~run_id ~notice request reqd =
  let base_path = (Mcp_server.workspace_config state).base_path in
  let thread_id = Ag_ui.keeper_thread_id keeper_name in
  let response = respond_sse ~sw ~clock request reqd in
  fork_response ~sw ~keeper_name ~run_id response (fun (_ : Eio.Switch.t) ->
    send_all response
      ((Ag_ui.events_run_started ~thread_id ~run_id () :: notice ~thread_id)
       @ restore_frames ~base_path ~keeper_name ~thread_id ~run_id
           ~incident_id:(Random_id.uuid_v7 ()) None
       @ [ Ag_ui.run_finished ~thread_id ~run_id ~outcome:Run_succeeded () ]))
;;

(* The operation a RunAgentInput turn submits: a text message on the
   Dashboard surface with no connector, as chat/stream builds for a body
   with only a message. The route's principal wrote it, and
   [Stream.dashboard_person] names them for the Keeper it goes to. *)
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

let submit ~state ~base_path ~keeper_name ~thread_id ~principal ~pat_binding ~operation_id
    ~text =
  let open Result.Syntax in
  let* person =
    Server_keeper_chat_operation_input.dashboard_person ~keeper_name ~principal ~pat_binding Server_keeper_chat_request.Route_speaker
    |> Result.map_error (fun refusal -> `Caller refusal)
  in
  let* source =
    operation_source ~thread_id ~principal ~person
    |> Result.map_error (fun detail -> `Input detail)
  in
  let* () = Server_routes_http_keeper_stream.admit_to_unstarted_keeper ~state ~base_path ~keeper_name operation_id in
  Keeper_owner_registry.submit_operation ~base_path ~keeper_name ~operation_id ~source
    ~input:(operation_input ~text)
  |> Result.map_error (fun error -> `Owner error)
;;

(* {1 Finding the operation} (RFC D3 「operation 찾기와 중복 전송」) *)

(* What masc holds for an operation's user message, to compare a re-send
   with. The input is the text as the operator sent it. A user row holds the
   text as the store wrote it, with secrets redacted, so a re-send is
   compared with it in that form, by the sha256 the transcript index keeps:
   no history page is read. *)
type recorded =
  | Recorded_input of string
  | Recorded_row of string (** The row content's sha256. *)
  | Nothing_recorded
  (** The input is dropped when the operation settles, and an operation
      cancelled before its turn has no row. *)

let recorded ~base_path ~keeper_name (operation : Keeper_chat_operation.t) =
  let open Result.Syntax in
  match operation.input with
  | Some input ->
    let* decoded = Keeper_chat_operation_payload.input_of_json input in
    Ok (Recorded_input decoded.message)
  | None ->
    let id = Keeper_chat_operation.Operation_id.to_string operation.operation_id in
    let* request_id = Keeper_chat_delivery_identity.Request_id.of_string id in
    let delivery_key = Keeper_chat_delivery_identity.Operation request_id in
    let* row = Keeper_chat_store.accepted_user_row ~base_dir:base_path ~keeper_name ~delivery_key in
    (match row with
     | None -> Ok Nothing_recorded
     | Some { content_sha256; _ } -> Ok (Recorded_row content_sha256))
;;

(* What the last user message names. *)
type target =
  | Submit
  (** No masc id: the operation of the message's client id, which the store
      returns, refuses as edited, or creates (steps 1 and 3). *)
  | Attach of
      { operation_id : Keeper_chat_operation.Operation_id.t
      ; text : string
      }
  (** A masc id a snapshot gave, naming this operation, with the text the
      turn holds (step 2). *)
  | Edited of Keeper_chat_operation.Operation_id.t
  (** A masc id whose text differs from masc's: [idempotency_conflict]. *)
  | No_turn
  (** The id of a user row with no operation to attach to: no delivery or
      another kind of delivery wrote it, or its operation is no longer held. *)

(* [row_sha256] is the re-sent text in the form a user row holds it. *)
let attach_or_edited ~text ~row_sha256 (operation : Keeper_chat_operation.t) recorded =
  let attach text = Attach { operation_id = operation.operation_id; text } in
  match recorded with
  | Nothing_recorded -> attach text
  | Recorded_input input ->
    if String.equal input text then attach input else Edited operation.operation_id
  | Recorded_row sha256 ->
    if String.equal sha256 (row_sha256 ()) then attach text else Edited operation.operation_id
;;

(* [client_operation_id] is the operation of the message's client id. When
   the Keeper has none, the message id is read as a masc id: an operation of
   this Keeper, then a user row. The id's spelling decides nothing; each
   reading looks the value up. *)
let resolve ~base_path ~keeper_name ~client_operation_id ~message_id ~text =
  let open Result.Syntax in
  let exact operation_id =
    Keeper_owner_registry.exact_operation ~base_path ~keeper_name operation_id
    |> Result.map_error (fun error -> `Owner error)
  in
  let store result = Result.map_error (fun detail -> `Store detail) result in
  let row_sha256 () = Keeper_chat_store.user_text_sha256 ~base_dir:base_path ~keeper_name text in
  let* client_operation = exact client_operation_id in
  match client_operation with
  | Some (_ : Keeper_chat_operation.t) -> Ok Submit
  | None ->
    let* named =
      match Keeper_chat_operation.Operation_id.of_string message_id with
      | Error (_ : string) -> Ok None
      | Ok operation_id -> exact operation_id
    in
    (match named with
     | Some operation ->
       let* recorded = store (recorded ~base_path ~keeper_name operation) in
       Ok (attach_or_edited ~text ~row_sha256 operation recorded)
     | None ->
       let* row =
         store (Keeper_chat_store.user_row ~base_dir:base_path ~keeper_name ~row_id:message_id)
       in
       (match row with
        | None -> Ok Submit
        | Some { delivery = No_accepted_delivery; _ } -> Ok No_turn
        | Some { delivery = Accepted_for (Operation request_id); content_sha256 } ->
          let* operation_id =
            store
              (Keeper_chat_operation.Operation_id.of_string
                 (Keeper_chat_delivery_identity.Request_id.to_string request_id))
          in
          let* operation = exact operation_id in
          (match operation with
           | None -> Ok No_turn
           | Some operation ->
             Ok (attach_or_edited ~text ~row_sha256 operation (Recorded_row content_sha256)))
        | Some
            { delivery =
                Accepted_for
                  ( Operation_checkpoint _ | Operation_native _ | Workspace_message _
                  | Connector_message _ | Approval_lifecycle _ | Autonomous_turn _
                  | Operator_reply _ )
            ; _
            } -> Ok No_turn))
;;

type joining =
  | Submitting
  | Attaching

(* An operation the message names, read again once the live sink is
   registered, so its end reaches the response whenever it settles. *)
let attach ~base_path ~keeper_name operation_id =
  let open Result.Syntax in
  let* operation =
    Keeper_owner_registry.exact_operation ~base_path ~keeper_name operation_id
    |> Result.map_error (fun error -> `Owner error)
  in
  let* projection =
    Keeper_owner_registry.operation_projection ~base_path ~keeper_name
    |> Result.map_error (fun error -> `Owner (Keeper_owner_registry.Command_lookup_failed error))
  in
  match operation with
  | None -> Error `Gone
  | Some operation ->
    Ok { Keeper_owner.operation; existing = true; queued_count = projection.queued_count }
;;

let public_error_frame ~keeper_name ~incident_id kind ~detail =
  let public = Server_keeper_chat_public_error.make ~incident_id kind in
  Log.Keeper.warn ~keeper_name "agui_run incident_id=%s code=%s detail=%s" public.incident_id
    public.code detail;
  Ag_ui.chat_event_to_sse (Ag_ui.run_error ~message:public.message ~code:public.code ())
;;

let refusal_frame ~keeper_name ~operation_id = function
  | (`Input _ | `Owner _ | `Caller _ | `Not_started) as refusal ->
    Server_routes_http_keeper_stream.submit_refusal_frame ~keeper_name ~operation_id refusal
  | `Gone ->
    public_error_frame ~keeper_name ~incident_id:operation_id Unknown_operation
      ~detail:"the operation the message names is no longer held"
;;

(* A run whose one frame is a RUN_ERROR. *)
let refuse ~sw ~clock ~keeper_name ~run_id frame request reqd =
  let response = respond_sse ~sw ~clock request reqd in
  fork_response ~sw ~keeper_name ~run_id response (fun (_ : Eio.Switch.t) ->
    ignore (Server_sse_response.send response frame : Server_sse_response.outcome))
;;

type turn =
  { run_id : string
  ; message_id : string
  ; text : string
  ; skipped : Ag_ui_run_input.skipped_part list
  ; operation_id : Keeper_chat_operation.Operation_id.t
  }

(* The response after the submit. A new operation sends the snapshot, then
   its live frames. An operation already there sends the snapshot and end
   now when it settled, or once it settles (RFC D3 「이벤트 순서」). *)
let serve_accepted ~response ~queue ~base_path ~keeper_name ~thread_id turn
    (acceptance : Keeper_operation_inventory.operation_acceptance) =
  let operation = acceptance.operation in
  let operation_key = Keeper_chat_operation.Operation_id.to_string turn.operation_id in
  let rows () =
    restore_frames ~base_path ~keeper_name ~thread_id ~run_id:turn.run_id ~incident_id:operation_key
      (Some { operation_id = turn.operation_id; text = turn.text })
  in
  let head =
    Ag_ui.run_started ~thread_id ~run_id:turn.run_id
      ~acceptance:
        { operation_id = operation_key
        ; state = Server_routes_http_keeper_stream.operation_run_state operation.state
        ; queued_count = acceptance.queued_count
        ; interactive = None
        }
      ()
    :: skipped_notice ~thread_id ~run_id:turn.run_id ~message_id:turn.message_id turn.skipped
  in
  let pump mode =
    let ending =
      Server_sse_pump.run ~source:(Server_sse_pump.Queue.source queue)
        ~step:(step ~run_id:turn.run_id mode)
        ~closed:(fun () -> Server_sse_response.await_closed response)
        ~send:(Server_sse_response.send response)
    in
    match ending with
    | Client_gone | Stalled | Finished -> ()
    | Source_stopped ->
      (* The client fell this many frames behind and some were dropped, so
         this response can no longer end the run truthfully. It closes as a
         dropped connection does: the operation goes on, and the client gets
         its end by sending the message again (RFC D3 「못 하는 것」). *)
      Log.Keeper.warn ~keeper_name "agui run stream closed operation=%s: the client was %d events behind"
        operation_key Server_routes_http_keeper_stream.keeper_chat_max_queued_events
  in
  let opened events =
    match Server_sse_response.send response (sse events) with
    | Written -> true
    | Closed | Stalled -> false
  in
  match acceptance.existing with
  | false -> if opened (head @ rows ()) then pump Live_frames
  | true ->
    (match Server_keeper_chat_operation_runner.operation_run_close ~base_path ~keeper_name operation with
     | Some { run_end; item_ends = _ } ->
       send_all response (head @ rows () @ [ Ag_ui.with_run_id ~run_id:turn.run_id run_end ])
     | None -> if opened head then pump (Settled_rows rows))
;;

let stream_turn ~sw ~clock ~state ~principal ~pat_binding ~keeper_name ~joining turn request
    reqd =
  let base_path = (Mcp_server.workspace_config state).base_path in
  let thread_id = Ag_ui.keeper_thread_id keeper_name in
  let operation_key = Keeper_chat_operation.Operation_id.to_string turn.operation_id in
  let queue =
    Server_sse_pump.Queue.create ~max_queued_events:Server_routes_http_keeper_stream.keeper_chat_max_queued_events
  in
  let response =
    respond_sse ~sw ~clock request reqd
      ~idle:(fun () ->
        Server_routes_http_keeper_stream.keeper_chat_idle
          ~operation:(fun () ->
            Server_routes_http_keeper_stream.read_operation ~base_path ~keeper_name ~operation_id:operation_key
              turn.operation_id)
          ~run_close:(Server_keeper_chat_operation_runner.operation_run_close ~base_path ~keeper_name)
          ~queue_run_end:(fun close -> Server_sse_pump.Queue.push queue (Run_end close)))
  in
  fork_response ~sw ~keeper_name ~run_id:turn.run_id response (fun stream_sw ->
    (* Registered before the submit, so every event of a new operation reaches
       this response. *)
    let unregister =
      Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name ~operation_id:operation_key
        (fun ~position:_ event -> Server_sse_pump.Queue.push queue (Live event))
    in
    Eio.Switch.on_release stream_sw unregister;
    let accepted =
      match joining with
      | Submitting ->
        submit ~state ~base_path ~keeper_name ~thread_id ~principal ~pat_binding
          ~operation_id:turn.operation_id ~text:turn.text
      | Attaching -> attach ~base_path ~keeper_name turn.operation_id
    in
    match accepted with
    | Error refusal ->
      ignore
        (Server_sse_response.send response
           (refusal_frame ~keeper_name ~operation_id:operation_key refusal)
         : Server_sse_response.outcome)
    | Ok acceptance ->
      serve_accepted ~response ~queue ~base_path ~keeper_name ~thread_id turn acceptance)
;;

let handle ~sw ~clock ~principal ~pat_binding state request reqd =
  let submitted_by = Auth_gate.actor_of_principal principal in
  match keeper_of_path (Http_server_eio.Request.path request) with
  | None ->
    Server_auth.respond_json_value_with_cors ~status:`Not_found request reqd
      (error_json "the path names no Keeper: it is /api/v1/ag-ui/keepers/<keeper>")
  | Some keeper_name ->
    Http_server_eio.Request.read_body_async reqd (fun body ->
      match Ag_ui_run_input.interpret ~keeper_name body with
      | Error rejection ->
        Server_auth.respond_json_value_with_cors ~status:`Bad_request request reqd
          (error_json (Ag_ui_run_input.rejection_message rejection))
      | Ok { run_id; protocol; request = input } ->
        warn_protocol ~keeper_name protocol;
        (match input with
         | No_user_message ->
           close_without_turn ~sw ~clock ~state ~keeper_name ~run_id
             ~notice:(fun ~thread_id:_ -> []) request reqd
         | No_text { message_id; skipped } ->
           close_without_turn ~sw ~clock ~state ~keeper_name ~run_id
             ~notice:(fun ~thread_id -> skipped_notice ~thread_id ~run_id ~message_id skipped)
             request reqd
         | Turn { message_id; text; skipped } ->
           (match Ag_ui_run_input.operation_id ~submitted_by ~keeper_name ~message_id with
            | Error detail ->
              Server_auth.respond_json_value_with_cors ~status:`Bad_request request reqd
                (error_json detail)
            | Ok client_operation_id ->
              let base_path = (Mcp_server.workspace_config state).base_path in
              let client_key = Keeper_chat_operation.Operation_id.to_string client_operation_id in
              let turn ~operation_id ~text = { run_id; message_id; text; skipped; operation_id } in
              let refuse frame = refuse ~sw ~clock ~keeper_name ~run_id frame request reqd in
              (match resolve ~base_path ~keeper_name ~client_operation_id ~message_id ~text with
               | Error (`Owner error) ->
                 refuse
                   (Server_routes_http_keeper_stream.submit_refusal_frame ~keeper_name ~operation_id:client_key
                      (`Owner error))
               | Error (`Store detail) ->
                 refuse
                   (public_error_frame ~keeper_name ~incident_id:client_key Store_unreadable
                      ~detail)
               | Ok Submit ->
                 stream_turn ~sw ~clock ~state ~principal ~pat_binding ~keeper_name
                   ~joining:Submitting
                   (turn ~operation_id:client_operation_id ~text)
                   request reqd
               | Ok (Attach { operation_id; text = recorded }) ->
                 stream_turn ~sw ~clock ~state ~principal ~pat_binding ~keeper_name
                   ~joining:Attaching
                   (turn ~operation_id ~text:recorded)
                   request reqd
               | Ok (Edited operation_id) ->
                 refuse
                   (public_error_frame ~keeper_name
                      ~incident_id:(Keeper_chat_operation.Operation_id.to_string operation_id)
                      Idempotency_conflict
                      ~detail:"a re-sent message's text differs from the text masc holds for it")
               | Ok No_turn ->
                 close_without_turn ~sw ~clock ~state ~keeper_name ~run_id
                   ~notice:(fun ~thread_id -> skipped_notice ~thread_id ~run_id ~message_id skipped)
                   request reqd))))
;;

module For_testing = struct
  type nonrec item = item =
    | Live of Ag_ui.event
    | Run_end of Server_keeper_chat_operation_runner.run_close

  type nonrec mode = mode =
    | Live_frames
    | Settled_rows of (unit -> Ag_ui.event list)

  let step = step

  type nonrec pending_user = pending_user =
    { operation_id : Keeper_chat_operation.Operation_id.t
    ; text : string
    }

  let snapshot = snapshot
end
