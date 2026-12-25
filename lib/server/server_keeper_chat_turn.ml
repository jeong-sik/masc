module Reply = Server_keeper_chat_reply
module Rows = Server_keeper_chat_rows
module Transcript = Server_keeper_operation_transcript
module Stream_bridge = Keeper_chat_agent_core_stream_bridge

type queued_turn_failure_kind =
  | Turn_failed
  | Turn_cancelled
  | Transcript_persist_failed
  | Stream_projection_failed

type turn_failure =
  { kind : queued_turn_failure_kind
  ; detail : string
  ; issue : Keeper_chat_notice.t
  ; turn_ref : Ids.Turn_ref.t option
  }

type queued_turn_outcome =
  | Delivered of { outcome_ref : string }
  | Handed_over of { outcome_ref : string }
  | Failed of turn_failure

type submission =
  { operation_id : Keeper_owner.Chat_operation.Operation_id.t
  ; admission_token : Keeper_turn_dispatch_authority.token
  ; surface : Surface_ref.t
  ; speaker : Keeper_chat_store.speaker
  ; conversation_id : string option
  ; external_message_id : string option
  ; workspace_id : string option
  ; extra_mentions : Keeper_identity.Keeper_id.t list
  ; passive_quote : Keeper_chat_store.passive_quote option
  ; dashboard_sender : Authz_types.User_id.t option
  ; input_writers : Outside_text_writer.identity list
  ; input_marker : Keeper_input_marker.t
  ; chat_writer : Keeper_chat_writer.t
  }

let queued_turn_failure_kind_to_string = function
  | Turn_failed -> "turn_failed"
  | Turn_cancelled -> "turn_cancelled"
  | Transcript_persist_failed -> "transcript_persist_failed"
  | Stream_projection_failed -> "stream_projection_failed"

(* Total mapping into the closed operation-ledger vocabulary; the queued kind's
   full name still travels in the failure detail. *)
let chat_operation_failure_kind_of_queued = function
  | Turn_failed -> Keeper_chat_operation.Turn_exception
  | Turn_cancelled -> Keeper_chat_operation.Turn_cancelled
  | Transcript_persist_failed | Stream_projection_failed ->
    Keeper_chat_operation.Delivery_failed

(* The stored attachments the asker sent: each request attachment's own id,
   or the attachment route its data points at. Attachment blocks are already
   among the request attachments after hydration, and an image URL block is
   an http(s) location, never a stored attachment. Text is never searched
   for ids. *)
let canonical_user_attachment_ids (payload : Server_keeper_chat_request.keeper_chat_stream_request) =
  List.fold_left
    (fun ids (att : Keeper_chat_store.attachment) ->
       let named =
         match Attachment_store.id_of_reference att.id with
         | Some _ as id -> id
         | None -> Attachment_store.id_of_reference att.data
       in
       match named with
       | Some id when not (List.mem id ids) -> ids @ [ id ]
       | Some _ | None -> ids)
    [] payload.Server_keeper_chat_request.attachments

(* The attachments a tool call stored, as its committed row's typed
   [made_attachments] field names them. The call's output text is never
   scanned: an id a tool merely quoted is not a file it made. *)
let tool_result_attachment_ids ~dated_store_root ~keeper_name ~execution_id =
  Server_tool_made_attachments.by_execution ~dated_store_root ~keeper_name [ execution_id ]
    execution_id

(* One run of a claimed operation, from its [Run_started] to its end. *)
type turn =
  { payload : Server_keeper_chat_request.keeper_chat_stream_request
  ; submission : submission
  ; base_path : string
  ; redaction : Keeper_secret_redaction.t
  ; rows : Rows.t
  ; stream : Keeper_turn_stream.t
  ; media : Keeper_stream_media_accum.t
      (* Files the model made while it answered. The stream shows them live and
         the row keeps them as chat blocks, so a reload shows them too. Files
         are content-addressed, so the two share one. *)
  ; events : Keeper_chat_events.t
  ; mutable answered_by : Ids.Turn_ref.t option
      (* Which turn the answer or the refusal came from, once that is known. An
         exception that ends the turn after that still names it. *)
  }

(* How the turn ended, before its reader is told. *)
type ending =
  | Answered of Reply.canonical_reply_payload
  | Stopped of
      { message : string
      ; failure : turn_failure
      }

let keeper_name turn = turn.payload.name
let redact_text turn = Keeper_secret_redaction.redact_text turn.redaction

let publish_start events ~run_id ~thread_id ~message_id ~batch_binding payload =
  let generation =
    Keeper_chat_events.publish_with_sequence events (Run_started { run_id; thread_id })
  in
  Option.iter
    (fun (operation_id, execution_id) ->
       Keeper_chat_events.publish events (Batch_bound { operation_id; execution_id }))
    batch_binding;
  List.iter
    (fun attachment_id ->
       Keeper_chat_events.publish events
         (Attachment_emitted
            { attachment_id
            ; role = Keeper_chat_events.Attachment_user
            ; tool_call_id = None
            ; caption = None
            }))
    (canonical_user_attachment_ids payload);
  Keeper_chat_events.publish events (Text_message_start { message_id; role = Assistant });
  generation
;;

let on_event turn event =
  let stream_scope = Keeper_turn_stream.on_event turn.stream event in
  Keeper_stream_media_accum.on_event ~stream_scope turn.media event
;;

(* A call whose place in the stream is unknown ends the turn. The mapping of
   a response is reported before its tools run, so none of them acts under a
   name the reader cannot follow. The record of a finished call is already
   committed, and going on would let the transcript claim an answer without
   the call behind it. *)
let require_mapping turn = function
  | Ok () -> ()
  | Error detail ->
    Log.Keeper.warn ~keeper_name:(keeper_name turn)
      "keeper chat tool call was not matched to its stream: %s" detail;
    failwith ("tool stream occurrence mapping rejected: " ^ detail)
;;

let on_tool_stream_observation turn observation =
  (match observation with
   | Keeper_hooks_agent_core.Runtime_attempt_started _ ->
     Keeper_stream_media_accum.start_runtime_attempt turn.media
   | Keeper_hooks_agent_core.Turn_collected _
   | Keeper_hooks_agent_core.Turn_restored _
   | Keeper_hooks_agent_core.Client_reported _
   | Keeper_hooks_agent_core.Turn_closed_without_sources _ -> ());
  require_mapping turn (Keeper_turn_stream.on_observation turn.stream observation)
;;

let on_tool_result_ready turn ~tool_call_id ~turn:turn_index ~planned_index ~execution_id
      ~is_error =
  require_mapping turn
    (Keeper_turn_stream.on_tool_result_ready turn.stream ~tool_call_id ~turn:turn_index
       ~planned_index ~execution_id ~is_error)
;;

let append_user_row turn ~user_row_origin ~continuation_channel =
  match (user_row_origin : Keeper_chat_store.user_row_origin) with
  | Already_persisted_upstream -> Ok ()
  | Needs_append ->
    let { payload; submission; _ } = turn in
    Result.bind (Rows.request_id turn.rows) (fun request_id ->
      Keeper_chat_store.append_user_message_once
        ~base_dir:turn.base_path
        ~keeper_name:payload.name
        ~delivery_key:(Keeper_chat_delivery_identity.Operation request_id)
        ~content:payload.message
        ~attachments:payload.attachments
        ~surface:submission.surface
        ~speaker:submission.speaker
        ?conversation_id:submission.conversation_id
        ?external_message_id:submission.external_message_id
        ?workspace_id:submission.workspace_id
        ?sender_workspace_id:
          (Keeper_continuation_channel.slack_sender_team_id continuation_channel)
        ?dashboard_sender:submission.dashboard_sender
        ?passive_quote:submission.passive_quote
        ~mention_policy:(Keeper_chat_operation_payload.mention_policy submission.surface)
        ~extra_mentions:submission.extra_mentions
        ()
      |> Result.map ignore)
;;

(* Whether a Keeper can take a turn lives in the registry, not on disk. The
   dispatch reads the Keeper's meta, which an unregistered one still has, so
   without this check the message is stored first and the turn then fails on
   the registry with a raw payload beside it (#25529). A missing entry covers
   the moment before autoboot and a stopped Keeper alike, so the failure names
   that fact and offers both a retry and a start. *)
let admit turn ~user_row_origin ~continuation_channel =
  let open Result.Syntax in
  let require condition cause =
    if condition then Ok () else Error { Keeper_request_failure.cause }
  in
  let keeper = keeper_name turn in
  let* () =
    require
      (Keeper_registry.is_registered ~base_path:turn.base_path keeper)
      (Keeper_request_failure.Keeper_not_registered { keeper })
  in
  let* () =
    require
      (String.trim keeper <> ""
       && String.equal keeper
            (Keeper_invocation_contract.direct_message_target_name turn.payload.direct_message))
      Keeper_request_failure.Chat_identity_mismatch
  in
  append_user_row turn ~user_row_origin ~continuation_channel
  |> Result.map_error (fun detail ->
    { Keeper_request_failure.cause = Keeper_request_failure.User_row_unpersisted { detail } })
;;

let approval_gate turn ~clock ~continuation_channel =
  Server_keeper_chat_request.approval_gate_for_speaker turn.submission.speaker
    ~create:(fun () ->
      let keeper_name = keeper_name turn in
      Keeper_tool_approval_gate.create
        ~origin:(Keeper_tool_approval_gate.origin_of_channel ~keeper_name continuation_channel)
        ~registry:(Keeper_tool_approval_registry.shared ())
        ~late_approvals:(Keeper_late_approval.shared ())
        ~publish:(Keeper_turn_stream.publish turn.stream)
        ~redact_text:(Keeper_secret_redaction.redact_approval_text turn.redaction)
        ~clock
        ~base_path:turn.base_path
        ~keeper_name
        ~timeout_sec:Keeper_config.keeper_tool_approval_timeout_sec_opt)
;;

(* A dispatch that raised is not tried again: a second one would repeat what
   the provider and the tools already did. *)
let dispatch turn ~sw ~state ~clock ~agent_name ~continuation_channel =
  let { payload; submission; _ } = turn in
  match
    Reply.execute_keeper_stream_tool_streaming ~sw ~clock ~on_event:(on_event turn)
      ~on_tool_stream_observation:(on_tool_stream_observation turn)
      ~on_tool_result_ready:(on_tool_result_ready turn)
      ?approval_gate:(approval_gate turn ~clock ~continuation_channel)
      ~operation_id:submission.operation_id ~admission_token:submission.admission_token state
      ~agent_name ~message:payload.direct_message
      ~input_speaker:
        (Server_keeper_chat_request.input_speaker_of_request
           ~chat_writer:submission.chat_writer payload)
      ~chat_writer:submission.chat_writer ~input_writers:submission.input_writers
      ~input_marker:submission.input_marker ~continuation_channel
  with
  | dispatched -> Ok dispatched
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    let exn = Printexc.to_string exn in
    Log.Keeper.warn "keeper_stream: streaming dispatch raised: %s" exn;
    Error
      { Keeper_request_failure.cause =
          Keeper_request_failure.Raised
            { site = Keeper_request_failure.Stream_streaming_call; exn }
      }
;;

let made_media turn =
  match Keeper_stream_media_accum.to_chat_blocks ~base_dir:turn.base_path turn.media with
  | [] -> None
  | blocks -> Some blocks
;;

(* Writes the rows, then tells a live reader which of them hold the calls. *)
let write turn ?blocks ?turn_ref ?reply_capture ~tool_calls settlement =
  let open Result.Syntax in
  let* () = Rows.write turn.rows ?blocks ?turn_ref ?reply_capture ~tool_calls settlement in
  let+ events = Rows.committed_tool_events turn.rows tool_calls in
  List.iter (Keeper_turn_stream.publish turn.stream) events
;;

(* The reader gets [message] either way. The operation records that the rows
   were not written, when they were not. *)
let stopped ~message ~kind ~issue ~turn_ref written =
  let kind, detail =
    match written with
    | Ok () -> kind, message
    | Error detail ->
      Transcript_persist_failed, Keeper_request_failure.sanitize_person_text detail
  in
  Stopped { message; failure = { kind; detail; issue; turn_ref } }
;;

(* The failure row is typed, not something the Keeper said: a person sees it,
   the message it failed to answer stays pending for the Keeper's next turn,
   and the Keeper never reads the error as its own words. Media that was
   already shown live stays with it. *)
let refuse_with turn ~kind ~failure_kind ~issue ~turn_ref message =
  if Option.is_some turn_ref then turn.answered_by <- turn_ref;
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string ChatTransportFailures)
    ~labels:
      [ "keeper", keeper_name turn
      ; "source", Surface_ref.lane_label turn.submission.surface
      ]
    ();
  write turn ?blocks:(made_media turn) ?turn_ref
    ~tool_calls:(Keeper_turn_stream.tool_calls_for_failure turn.stream)
    (Transcript.Request_failed
       { content = Reply.persisted_error_reply message; failure_kind = Some failure_kind })
  |> stopped ~message ~kind ~issue ~turn_ref
;;

let refuse turn ~kind ~turn_ref (failure : Keeper_request_failure.t) =
  refuse_with turn ~kind ~turn_ref
    ~failure_kind:(Keeper_request_failure.failure_kind failure)
    ~issue:(Keeper_chat_notice.of_request failure)
    (Keeper_request_failure.summary failure)
;;

let refuse_dispatch turn ~failure_class ~message failure =
  (* An operator's interrupt is a cancelled turn, not a crash (#28810). *)
  let kind, failure_kind, issue =
    match (failure_class : Tool_result.tool_failure_class) with
    | Operator_cancelled ->
      ( Turn_cancelled
      , Keeper_request_failure.Failure_kind.Cancelled
      , Keeper_chat_notice.interrupted )
    | Dependency_unavailable | Policy_rejection | Runtime_failure | Workflow_rejection ->
      ( Turn_failed
      , Keeper_request_failure.Failure_kind.No_answer
      , Keeper_chat_notice.unspecified )
  in
  match failure with
  | Some (failure, turn_ref) -> refuse turn ~kind ~turn_ref failure
  | None -> refuse_with turn ~kind ~failure_kind ~issue ~turn_ref:None message
;;

let refuse_payload turn ~body error =
  let detail = Reply.canonical_reply_payload_error_to_string error in
  let logged =
    match (error : Reply.canonical_reply_payload_error) with
    | Malformed_reply_json { parser_detail } -> redact_text turn parser_detail
    | Reply_payload_not_object
    | Missing_payload_field _
    | Duplicate_payload_field _
    | Invalid_payload_field_type _
    | Unknown_turn_outcome
    | Invalid_turn_ref
    | Invalid_external_effect_target _ -> detail
  in
  Log.Keeper.error
    "keeper_stream: canonical terminal projection rejected keeper=%s error=%s"
    (keeper_name turn) logged;
  refuse turn ~kind:Stream_projection_failed ~turn_ref:(Reply.turn_ref_of_body_opt body)
    { cause =
        Reply_contract_rejected
          { field = Reply.reply_contract_field_of_payload_error error; detail }
    }
;;

(* The record of the provider input behind the answer, when it is this turn's. *)
let capture_of_turn ~turn_ref (capture : Keeper_reply_capture.t option) =
  let unobserved = { Keeper_reply_capture.turn_ref; availability = Unobserved } in
  match capture with
  | None -> unobserved
  | Some capture when Ids.Turn_ref.equal capture.turn_ref turn_ref -> capture
  | Some _ ->
    Log.Keeper.warn "Keeper reply capture turn differs from delivered turn";
    unobserved
;;

let keep_reply turn ~blocks ~reply_capture (reply : Reply.canonical_reply_payload) =
  let turn_ref = reply.turn_ref in
  let tool_calls = Keeper_turn_stream.tool_calls turn.stream in
  let open Result.Syntax in
  let* pending =
    Keeper_direct_gate_continuation.pending ~base_path:turn.base_path
      ~keeper_name:(keeper_name turn) ~operation_id:turn.submission.operation_id
  in
  match
    Rows.kept_of_reply ~waits:(Option.is_some pending) ~turn_outcome:reply.turn_outcome
      ~reply:reply.visible_reply
  with
  | Answer words ->
    write turn ?blocks ~turn_ref ~reply_capture:(capture_of_turn ~turn_ref reply_capture)
      ~tool_calls (Transcript.Reply words)
  | Row_without_answer content ->
    write turn ?blocks ~turn_ref ~tool_calls (Transcript.Reply content)
  | Words_before_waiting content ->
    write turn ?blocks ~turn_ref ~tool_calls
      (Transcript.Words_before_waiting { content; turn_ref })
  | Tool_calls_only -> write turn ~turn_ref ~tool_calls Transcript.Runtime_deferred
;;

let deliver turn ~reply_capture (reply : Reply.canonical_reply_payload) =
  let { turn_ref; turn_outcome; visible_reply; _ } : Reply.canonical_reply_payload = reply in
  turn.answered_by <- Some turn_ref;
  let blocks = Rows.blocks_of_reply ~reply:visible_reply ~turn_outcome (made_media turn) in
  if Rows.shows_nothing ~reply:visible_reply ~turn_outcome blocks
  then
    refuse turn ~kind:Turn_failed ~turn_ref:(Some turn_ref)
      { cause = Keeper_request_failure.No_visible_reply }
  else (
    match keep_reply turn ~blocks ~reply_capture reply with
    | Ok () -> Answered reply
    | Error detail ->
      let detail = Keeper_request_failure.sanitize_person_text detail in
      Stopped
        { message = detail
        ; failure =
            { kind = Transcript_persist_failed
            ; detail
            ; issue = Reply.projection_failure_issue reply
            ; turn_ref = Some turn_ref
            }
        })
;;

let settle turn (dispatched : (Reply.dispatched, Keeper_request_failure.t) result) =
  match dispatched with
  | Error failure -> refuse turn ~kind:Turn_failed ~turn_ref:None failure
  | Ok (Refused { failure_class; message; failure }) ->
    refuse_dispatch turn ~failure_class ~message failure
  | Ok (Settled { body; reply_capture }) ->
    (match Reply.canonical_reply_payload_of_body ~redact_text:(redact_text turn) body with
     | Error error -> refuse_payload turn ~body error
     | Ok reply -> deliver turn ~reply_capture reply)
;;

(* A turn that an operator's interrupt or a crash ended. The Owner writes its
   failure row, so only the tools it already ran keep theirs, by the rule a
   refused turn uses: calls that are sealed or that ran stay, and the rest of
   the open provider scope is left out. *)
let ended turn ~kind ~issue message =
  write turn
    ~tool_calls:(Keeper_turn_stream.tool_calls_for_failure turn.stream)
    Transcript.Runtime_deferred
  |> stopped ~message ~kind ~issue ~turn_ref:turn.answered_by
;;

(* The same for a turn that the Owner stops by cancelling its fiber. The
   cancellation is in flight, so the write runs protected and its commit events
   are not published: the bus can wait for its reader, and a stop must not. A
   deadline would not shorten the stop, because the store write runs in a
   systhread that cancellation cannot end once submitted. A write that fails is
   logged and never replaces the cancellation. *)
let keep_calls_of_cancelled turn =
  let not_kept detail =
    Log.Keeper.error ~keeper_name:(keeper_name turn)
      "keeper_stream: tool rows of the cancelled turn were not kept: %s" detail
  in
  match
    Eio.Cancel.protect (fun () ->
      Rows.write turn.rows
        ~tool_calls:(Keeper_turn_stream.tool_calls_for_failure turn.stream)
        Transcript.Runtime_deferred)
  with
  | Ok () -> ()
  | Error detail -> not_kept detail
  | exception exn -> not_kept (Printexc.to_string exn)
;;

let run turn ~state ~clock ~agent_name ~user_row_origin ~continuation_channel =
  match
    Eio.Switch.run (fun sw ->
      Result.bind (admit turn ~user_row_origin ~continuation_channel) (fun () ->
        dispatch turn ~sw ~state ~clock ~agent_name ~continuation_channel)
      |> settle turn)
  with
  | ending -> ending
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    let backtrace = Printexc.get_raw_backtrace () in
    keep_calls_of_cancelled turn;
    Printexc.raise_with_backtrace exn backtrace
  | exception exn when Keeper_registry_types.is_operator_interrupt exn ->
    ended turn ~kind:Turn_cancelled ~issue:Keeper_chat_notice.interrupted
      Keeper_registry_types.operator_interrupt_detail
  | exception exn ->
    ended turn ~kind:Turn_failed ~issue:Keeper_chat_notice.unspecified
      (Keeper_request_failure.summary
         { cause = Raised { site = Stream_turn_body; exn = Printexc.to_string exn } })
;;

let publish_turn_failure events ~message (failure : turn_failure) =
  Keeper_chat_events.publish events Text_message_end;
  Keeper_chat_events.publish events
    (Keeper_chat_events.event_error ~issue:failure.issue message);
  Failed failure
;;

let operation_name turn =
  Keeper_owner.Chat_operation.Operation_id.to_string turn.submission.operation_id
;;

let publish_reply turn ~bridge ~run_id (reply : Reply.canonical_reply_payload) =
  let publish = Keeper_chat_events.publish turn.events in
  let { visible_reply; turn_outcome; turn_ref; external_effect_target }
    : Reply.canonical_reply_payload =
    reply
  in
  let projection =
    Keeper_chat_blocks.connector_projection ~turn_outcome ~reply:(Some visible_reply)
  in
  (match projection with
   | (Connector_text text | Connector_waiting_text text)
     when not (Stream_bridge.terminal_message_had_text bridge) ->
     List.iter
       (fun text -> publish (Text_delta { text; response = Server_text }))
       (Reply.split_keeper_reply_chunks text)
   | Connector_text _ | Connector_waiting_text _ | Connector_status _
   | Connector_no_visible_reply -> ());
  publish
    (Reply_details
       { reply = visible_reply
       ; turn_outcome
       ; turn_ref
       ; terminal_stream_scope = Stream_bridge.terminal_text_scope bridge
       });
  Option.iter
    (fun target -> publish (External_effect_completed { target }))
    external_effect_target;
  (match projection with
   | Connector_status { kind } ->
     publish (Status_block { kind });
     (match kind with
      | Keeper_chat_blocks.Continuation_checkpoint ->
        publish
          (Continuation_checkpoint
             { message = visible_reply; request_id = Some (operation_name turn) })
      | Keeper_chat_blocks.Awaiting_gate_approval -> ())
   | Connector_text _ | Connector_waiting_text _ | Connector_no_visible_reply -> ());
  Log.Keeper.info "keeper_stream: request terminal keeper=%s request_id=%s status=done"
    (keeper_name turn) (operation_name turn);
  publish Text_message_end;
  publish (Run_finished { run_id })
;;

let outcome_of_reply (reply : Reply.canonical_reply_payload) =
  let outcome_ref = Ids.Turn_ref.to_string reply.turn_ref in
  match reply.turn_outcome with
  | Handed_to_next_turn -> Handed_over { outcome_ref }
  | Visible_reply
  | Continuation_checkpoint
  | Input_restart
  | Terminal_effect_settled
  | Awaiting_gate_approval
  | No_visible_reply -> Delivered { outcome_ref }
;;

let publish_ending turn ~run_id ending =
  let bridge = Keeper_turn_stream.close turn.stream in
  let fail ~message failure =
    Log.Keeper.warn
      "keeper_stream: request terminal keeper=%s request_id=%s status=error message=%s"
      (keeper_name turn) (operation_name turn) message;
    publish_turn_failure turn.events ~message failure
  in
  match ending with
  | Stopped { message; failure } ->
    let message = redact_text turn message in
    if not (Keeper_turn_stream.calls_are_sealed turn.stream)
    then
      List.iter
        (Keeper_chat_events.publish turn.events)
        (Stream_bridge.fail_stream bridge ~reason:message).chat_events;
    fail ~message failure
  | Answered reply ->
    (match publish_reply turn ~bridge ~run_id reply with
     | () -> outcome_of_reply reply
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn ->
       let message = redact_text turn (Printexc.to_string exn) in
       fail ~message
         { kind = Stream_projection_failed
         ; detail = message
         ; issue = Reply.projection_failure_issue reply
         ; turn_ref = Some reply.turn_ref
         })
;;

let process_single_turn ~batch_binding ~user_row_origin ~submission ~state ~clock ~thread_id
      ~continuation_channel
      ~(payload : Server_keeper_chat_request.keeper_chat_stream_request) ~run_id ~message_id
      ~agent_name ~events =
  let config = Mcp_server.workspace_config state in
  let base_path = config.base_path in
  let keeper_name = payload.name in
  let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
  let generation = publish_start events ~run_id ~thread_id ~message_id ~batch_binding payload in
  let rows =
    Rows.create ~base_path ~keeper_name ~operation_id:submission.operation_id
      ~surface:submission.surface ~conversation_id:submission.conversation_id
  in
  let stream =
    Keeper_turn_stream.create ~base_path ~keeper_name
      ~source:(Keeper_native_task_journal.Operation submission.operation_id) ~redaction
      ~generation
      ~stored_attachments:(fun execution_id ->
        tool_result_attachment_ids ~dated_store_root:(Workspace.dated_store_root config)
          ~keeper_name ~execution_id)
      ~publish:(Keeper_chat_events.publish events)
  in
  let turn =
    { payload
    ; submission
    ; base_path
    ; redaction
    ; rows
    ; stream
    ; media = Keeper_stream_media_accum.create ()
    ; events
    ; answered_by = None
    }
  in
  run turn ~state ~clock ~agent_name ~user_row_origin ~continuation_channel
  |> publish_ending turn ~run_id
;;
