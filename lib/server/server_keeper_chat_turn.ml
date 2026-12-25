(* Bounded producer-consumer capacity for the worker-event stream; [Eio.Stream.add]
   blocks (backpressure) when the consumer lags. *)
let worker_events_buffer_size = 512

(* Events [push_worker_event] adds to the [worker_events] queue for
   [consume_worker_events] to read in order. A terminal result is staged with
   [stage_completion] and a client disconnect is signalled with
   [signal_client_disconnected]; neither is queued. *)
type keeper_stream_worker_event =
  | Stream_runtime_attempt_started of
      Keeper_chat_events.runtime_attempt_scope_disposition
      * string
      * int
  | Stream_event of int * Agent_core.Types.sse_event
  | Stream_native_tool_progress of int * int * string option * Runtime_native_tools.progress
  | Stream_native_tool_completion of int * int * string option * Runtime_native_tools.completion
  | Stream_chat_event of Keeper_chat_events.keeper_chat_event

and keeper_stream_completion =
  | Completion_terminal of
      { status : Server_keeper_chat_reply.keeper_stream_terminal_status
      ; body : string
      ; queued_outcome : queued_turn_outcome option
      }

and queued_turn_failure_kind =
  | Turn_failed
  | Turn_cancelled
  | No_visible_reply
  | Missing_turn_ref
  | Transcript_persist_failed
  | Stream_projection_failed

and queued_turn_outcome =
  | Delivered of { outcome_ref : string }
  | Handed_over of { outcome_ref : string }
  | Failed of
      { kind : queued_turn_failure_kind
      ; detail : string
      }

type turn_submission =
  | Owner_operation of
      { operation_id : Keeper_owner.Chat_operation.Operation_id.t
      ; admission_token : Keeper_turn_dispatch_authority.token
      ; execution_sw : Eio.Switch.t
      ; surface : Surface_ref.t
      ; speaker : Keeper_chat_store.speaker
      ; conversation_id : string option
      ; external_message_id : string option
      ; workspace_id : string option
      ; extra_mentions : Keeper_identity.Keeper_id.t list
      ; passive_quote : Keeper_chat_store.passive_quote option
      ; dashboard_sender : Authz_types.User_id.t option
      ; input_writers : Outside_text_writer.identity list
          (* Whose words the turn's rendered input carries. The turn adds
             them to its session record before it runs. *)
      ; input_marker : Keeper_input_marker.t
          (* The mark the rendered input's host lines open with. The turn
             names it in the Admitted Request Source. *)
      ; chat_writer : Keeper_chat_writer.t
          (* The judgment the turn's input speaker was built from. The turn
             owner and the principal read the same one. *)
      }

let queued_turn_failure_kind_to_string = function
  | Turn_failed -> "turn_failed"
  | Turn_cancelled -> "turn_cancelled"
  | No_visible_reply -> "no_visible_reply"
  | Missing_turn_ref -> "missing_turn_ref"
  | Transcript_persist_failed -> "transcript_persist_failed"
  | Stream_projection_failed -> "stream_projection_failed"

(* Total mapping into the closed operation-ledger vocabulary; the queued kind's
   full name still travels in the failure detail. *)
let chat_operation_failure_kind_of_queued = function
  | Turn_failed -> Keeper_chat_operation.Turn_exception
  | Turn_cancelled -> Keeper_chat_operation.Turn_cancelled
  | No_visible_reply | Missing_turn_ref -> Keeper_chat_operation.Turn_invariant
  | Transcript_persist_failed | Stream_projection_failed ->
    Keeper_chat_operation.Delivery_failed

let queued_delivery_outcome_of_turn_ref = function
  | Some turn_ref ->
      Delivered { outcome_ref = Ids.Turn_ref.to_string turn_ref }
  | None ->
      Failed
        { kind = Missing_turn_ref
        ; detail =
            "queued turn persisted a reply but the reply payload had no valid turn_ref"
        }

let committed_delivery_outcome ~turn_ref = function
  | Error persist_error -> Error persist_error
  | Ok () -> Ok (queued_delivery_outcome_of_turn_ref turn_ref)

let empty_reply_delivery_plan ~has_visible_blocks ~has_tool_calls =
  if has_visible_blocks
  then `Visible_blocks
  else if has_tool_calls
  then `Tool_calls_only
  else `Failure

(* A settled terminal tool already owns the delivery. Its tool record is
   persisted without a second assistant row, even when the source run contains
   diagnostic prose. Pending control boundaries still preserve their words.
   An input restart has no words to keep: the operation runs again from its
   input, and the row that answers is the next attempt's. Neither has a request
   that goes to the Keeper's next turn: that turn writes the answer. *)
let control_turn_delivery ~turn_outcome ~spoken =
  match (turn_outcome : Keeper_turn_outcome.t), spoken with
  | (Continuation_checkpoint | Awaiting_gate_approval), spoken ->
    `Assistant_row (Option.value spoken ~default:"")
  | (Terminal_effect_settled | Input_restart | Handed_to_next_turn), _ -> `Tool_calls_only
  | (Visible_reply | No_visible_reply), spoken ->
    (* Reached by their own arms, which carry the same answer for words. *)
    `Assistant_row (Option.value spoken ~default:"")

type keeper_stream_bridge_state = Keeper_chat_agent_core_stream_bridge.state

type translated_keeper_stream_event =
  Keeper_chat_agent_core_stream_bridge.translated_event =
  { bridge_state : keeper_stream_bridge_state
  ; chat_events : Keeper_chat_events.keeper_chat_event list
  }

let empty_keeper_stream_bridge_state ~generation () = Keeper_chat_agent_core_stream_bridge.empty_state ~generation ()
let translate_agent_core_stream_event = Keeper_chat_agent_core_stream_bridge.translate

(* Provider events that already passed the request's
   [Keeper_stream_text_redaction.Scoped] redactor, each under the stream scope
   it names, through the bridge and onto the chat bus in order. *)
let publish_stream_events ~redact_text ~base_dir ~publish bridge_state scoped_events =
  List.fold_left
    (fun bridge_state (stream_scope, evt) ->
       let translated =
         translate_agent_core_stream_event ~redact_text ~base_dir ~stream_scope
           bridge_state evt
       in
       List.iter publish translated.chat_events;
       translated.bridge_state)
    bridge_state scoped_events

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

(* The issue comes from this publisher, even when the journal failed to
   append its row. A prior segment's last event cannot identify this turn. *)
let publish_turn_failure events ~issue ~message outcome =
  Keeper_chat_events.publish events Text_message_end;
  Keeper_chat_events.publish events (Keeper_chat_events.event_error ~issue message);
  outcome, Some issue

(* [user_row_origin] and [submission] are required labelled arguments. Every
   caller presents the typed transcript provenance and execution ownership
   selected at its persistence boundary; this function never infers either
   from a connector label or message content. *)
let process_single_turn_with_outcome_ref ~on_turn_ref ~batch_binding ~user_row_origin ~submission
    ~state ~clock ~thread_id ~continuation_channel ~closed
    ~client_disconnects
    ~payload ~run_id ~message_id ~agent_name
    ~(events : Keeper_chat_events.t) =
  let record_turn_ref turn_ref =
    Option.iter (fun f -> f turn_ref) on_turn_ref
  in
  let base_path = (Mcp_server.workspace_config state).base_path in
  let redaction =
    Keeper_secret_redaction.snapshot ~base_path ~keeper_name:payload.Server_keeper_chat_request.name
  in
  let redact_text = Keeper_secret_redaction.redact_text redaction in
  let task_source = match submission with
    | Owner_operation {operation_id; _} -> Keeper_native_task_journal.Operation operation_id in
  let child_journal = Keeper_child_content_journal.create ~base_path
      ~keeper_name:payload.Server_keeper_chat_request.name ~source:task_source ~redact_text in
  let task_journal = Keeper_native_task_journal.create ~base_path
      ~keeper_name:payload.Server_keeper_chat_request.name ~source:task_source ~redact_text in
  let content_generation = Keeper_chat_events.publish_with_sequence events
    (Run_started { run_id; thread_id }) in
  Option.iter (fun (operation_id, execution_id) ->
    Keeper_chat_events.publish events (Batch_bound {operation_id; execution_id})) batch_binding;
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
  Keeper_chat_events.publish events
    (Text_message_start { message_id; role = Assistant });
  let completed_stream_lifecycle =
    [ Keeper_chat_store.Run_started
    ; Keeper_chat_store.Text_message_start
    ; Keeper_chat_store.Text_message_end
    ; Keeper_chat_store.Run_finished
    ]
  in
  let errored_stream_lifecycle =
    [ Keeper_chat_store.Run_started
    ; Keeper_chat_store.Text_message_start
    ; Keeper_chat_store.Text_message_end
    ; Keeper_chat_store.Run_error
    ]
  in
  let direct_message = Server_keeper_chat_request.direct_message_of_request payload in
  (* Stream model text deltas live with per-delta redaction. The typed AGENT_CORE
     bridge owns per-provider-message state so only the final provider
     message controls terminal resend suppression; canonical terminal content
     always comes from the assembled AGENT_CORE response carried by [body]. *)
  let worker_events = Eio.Stream.create worker_events_buffer_size in
  let worker_completion, worker_completion_resolver = Eio.Promise.create () in
  let client_disconnect, client_disconnect_resolver = Eio.Promise.create () in
  let terminal_delivery_mu = Eio.Mutex.create () in
  let staged_completion = ref None in
  let terminal_pushed = Atomic.make false in
  let client_disconnected = Atomic.make false in
  let stream_projection_done, stream_projection_done_resolver =
    Eio.Promise.create ()
  in
  let signal_stream_projection_done () =
    (* fire-and-forget: completion is idempotent and may race disconnect cleanup. *)
    ignore (Eio.Promise.try_resolve stream_projection_done_resolver () : bool)
  in
  (* Hands [completion] to the queue reader by resolving [worker_completion].
     Only the first call takes effect. *)
  let publish_completion completion =
    Eio.Mutex.use_rw ~protect:true terminal_delivery_mu (fun () ->
      if not (Atomic.get terminal_pushed)
      then (
        Atomic.set terminal_pushed true;
        ignore
          (Eio.Promise.try_resolve worker_completion_resolver completion : bool)))
  in
  (* Keeps [completion] for [publish_inline_completion] to publish when the
     turn ends. The queue reader sees nothing until then, and a later call
     replaces an earlier one. *)
  let stage_completion completion =
    Eio.Mutex.use_rw ~protect:true terminal_delivery_mu (fun () ->
      if not (Atomic.get terminal_pushed) then staged_completion := Some completion)
  in
  let await_projection_cutoff () =
    let cutoff =
      Eio.Fiber.first
        ~combine:(fun left right ->
          match left, right with
          | `Terminal, _ | _, `Terminal -> `Terminal
          | `Client_disconnected, `Client_disconnected -> `Client_disconnected)
        (fun () ->
           let (_ : keeper_stream_completion) = Eio.Promise.await worker_completion in
           `Terminal)
        (fun () ->
           Eio.Promise.await client_disconnect;
           `Client_disconnected)
    in
    (cutoff :> [ `Added | `Client_disconnected | `Terminal ])
  in
  let observe_stream_event_cutoff reason =
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string StreamProjectionEventCutoff)
      ~labels:[ "reason", reason ]
      ()
  in
  let signal_client_disconnected () =
    Atomic.set client_disconnected true;
    let (_ : bool) = Eio.Promise.try_resolve client_disconnect_resolver () in
    ()
  in
  let push_worker_event (event : keeper_stream_worker_event) =
    if !closed
    then observe_stream_event_cutoff "writer_closed"
    else if Atomic.get terminal_pushed
    then observe_stream_event_cutoff "terminal"
    else if Atomic.get client_disconnected
    then observe_stream_event_cutoff "client_disconnected"
    else (
      match
        Eio.Fiber.first
          ~combine:(fun left right ->
            match left, right with
            | `Added, _ | _, `Added -> `Added
            | `Terminal, _ | _, `Terminal -> `Terminal
            | `Client_disconnected, `Client_disconnected -> `Client_disconnected)
          (fun () ->
             Eio.Stream.add worker_events event;
             `Added)
          await_projection_cutoff
      with
      | `Added -> ()
      | `Terminal -> observe_stream_event_cutoff "terminal"
      | `Client_disconnected ->
        observe_stream_event_cutoff "client_disconnected")
  in
  (* The typed surface is the write-side truth; the label
     [chat_source] is its derivation, used for metric labels. *)
  let chat_surface =
    match submission with
    | Owner_operation { surface; _ } -> surface
  in
  let chat_source = Surface_ref.lane_label chat_surface in
  (* Authority derives from the arrival route. A non-empty
     [channel_user_id] means an arbitrary external person on that channel;
     a channel label without a user id (e.g. dashboard Copilot Dock) is
     still an authenticated dashboard operator, so it keeps Owner authority
     while recording the Gate surface label. *)
  let chat_speaker : Keeper_chat_store.speaker =
    match submission with
    | Owner_operation { speaker; _ } -> speaker
  in
  let operation_delivery_coordinates =
    match submission with
    | Owner_operation { conversation_id; external_message_id; workspace_id; _ } ->
      conversation_id, external_message_id, workspace_id
  in
  let operation_extra_mentions =
    match submission with
    | Owner_operation { extra_mentions; _ } -> extra_mentions
  in
  let operation_passive_quote =
    match submission with
    | Owner_operation { passive_quote; _ } -> passive_quote
  in
  let operation_dashboard_sender =
    match submission with
    | Owner_operation { dashboard_sender; _ } -> dashboard_sender
  in
  let queue_operation_id () =
    match submission with
    | Owner_operation { operation_id; _ } ->
      Keeper_chat_delivery_identity.Request_id.of_string
        (Keeper_owner.Chat_operation.Operation_id.to_string operation_id)
  in
  let queue_delivery_key () =
    queue_operation_id ()
    |> Result.map (fun operation_id ->
      Keeper_chat_delivery_identity.Operation operation_id)
  in
  let pending_direct_continuation () =
    match submission with
    | Owner_operation {operation_id; _} ->
      Keeper_direct_gate_continuation.pending ~base_path ~keeper_name:payload.Server_keeper_chat_request.name ~operation_id
  in
  (* Capture this attempt's incoming identity before dispatch consumes it. *)
  let operation_run =
    let open Result.Syntax in
    let* pending = pending_direct_continuation () in
    let+ native_call = match submission with
      | Owner_operation {operation_id; _} ->
        Keeper_owner_registry.direct_native_call ~base_path ~keeper_name:payload.Server_keeper_chat_request.name ~operation_id
        |> Result.map_error Keeper_owner_registry.command_error_to_string in
    Server_keeper_operation_transcript.run_of_claim ~pending ~native_call in
  let persist_operation_attempt ~settlement ?(tool_calls=[]) ?blocks ?turn_ref
      ?reply_capture ?stream_lifecycle () =
    let open Result.Syntax in
    (* A turn that a stop or an exception ended returned nothing to name it.
       The Owner's slot still knows which turn it was, so its rows say it. *)
    let turn_ref =
      match turn_ref with
      | Some _ -> turn_ref
      | None -> Keeper_turn_preview_owner.current_turn_ref ()
    in
    let* run = operation_run in
    let* operation_id = match submission with
      | Owner_operation {operation_id; _} ->
        Keeper_chat_delivery_identity.Request_id.of_string
          (Keeper_chat_operation.Operation_id.to_string operation_id) in
    let conversation_id, _, _ = operation_delivery_coordinates in
    Server_keeper_operation_transcript.persist ~base_dir:base_path
      ~keeper_name:payload.Server_keeper_chat_request.name ~operation_id ~run ~settlement ~tool_calls
      ~surface:chat_surface ?conversation_id ?blocks ?turn_ref ?reply_capture ?stream_lifecycle ()
  in
  let append_queued_user_row_once () =
    let open Result.Syntax in
    let* delivery_key = queue_delivery_key () in
    let conversation_id, external_message_id, workspace_id =
      operation_delivery_coordinates
    in
    match user_row_origin with
    | Keeper_chat_store.Needs_append ->
      Keeper_chat_store.append_user_message_once
        ~base_dir:base_path
        ~keeper_name:payload.Server_keeper_chat_request.name
        ~delivery_key
        ~content:payload.Server_keeper_chat_request.message
        ~attachments:payload.Server_keeper_chat_request.attachments
        ~surface:chat_surface
        ~speaker:chat_speaker
        ?conversation_id
        ?external_message_id
        ?workspace_id
        ?sender_workspace_id:(Keeper_continuation_channel.slack_sender_team_id continuation_channel)
        ?dashboard_sender:operation_dashboard_sender
        ?passive_quote:operation_passive_quote
        ~mention_policy:(Keeper_chat_operation_payload.mention_policy chat_surface)
        ~extra_mentions:operation_extra_mentions
        ()
      |> Result.map (fun _ -> ())
    | Keeper_chat_store.Already_persisted_upstream -> Ok ()
  in
  let append_queued_assistant_once ~content ?(tool_calls = []) ?blocks ?turn_ref
      ?reply_capture () =
    persist_operation_attempt
      ~settlement:(Server_keeper_operation_transcript.Reply content)
      ~tool_calls ?blocks ?turn_ref ?reply_capture ~stream_lifecycle:completed_stream_lifecycle ()
  in
  let append_queued_request_failure_once ?(tool_calls = []) ?blocks ?turn_ref
      ?failure_kind content =
    persist_operation_attempt
      ~settlement:(Server_keeper_operation_transcript.Request_failed { content; failure_kind })
      ~tool_calls ?blocks ?turn_ref ~stream_lifecycle:errored_stream_lifecycle ()
  in
  let append_queued_words_before_waiting_once ~content ~turn_ref ~tool_calls ?blocks () =
    persist_operation_attempt
      ~settlement:(Server_keeper_operation_transcript.Words_before_waiting { content; turn_ref })
      ~tool_calls ?blocks ~turn_ref ~stream_lifecycle:completed_stream_lifecycle ()
  in
  let append_queued_tool_calls_once ?turn_ref tool_calls =
    persist_operation_attempt ~settlement:Server_keeper_operation_transcript.Runtime_deferred
      ~tool_calls ?turn_ref ()
  in
  (* Collect generated media from the same stream so the assistant
     turn can persist it as reload-visible chat blocks. The bridge surfaces this
     media live over SSE; the persist site records it durably (see the persist arm
     below). Content-addressed, so the two persists reuse one file. *)
  let worker_media_accum = Keeper_stream_media_accum.create () in
  (* The same stream carries this turn's tool calls. Without collecting them the
     persist site below has nothing to pass as [?tool_calls], so history rows
     hold no tool rows and a reload loses the tool timeline the live stream
     showed. *)
  let worker_tool_accum = Keeper_stream_tool_accum.create () in
  let publish_tool_stream_protocol_error ?quarantined_occurrence kind detail =
    push_worker_event
      (Stream_chat_event
         (Keeper_chat_events.Agent_core_stream_protocol_error
            { kind
            ; quarantined_occurrence
            ; index = None
            ; tool_call_id = None
            ; event_type = None
            ; reason = Some detail
            ; raw_bytes = None
            }))
  in
  let on_event evt =
    Keeper_stream_tool_accum.on_event worker_tool_accum evt;
    let stream_scope =
      Keeper_stream_tool_accum.current_stream_scope worker_tool_accum
    in
    Keeper_stream_media_accum.on_event ~stream_scope worker_media_accum evt;
    push_worker_event (Stream_event (stream_scope, evt));
    (* The live bridge consumes the same raw event next and is the sole SSE
       protocol-error producer. Drain the durable collector's matching audit
       records without publishing a duplicate assistant diagnostic. *)
    let _drained_protocol_errors =
      Keeper_stream_tool_accum.take_protocol_errors worker_tool_accum
    in
    ()
  in
  let publish_tool_result_attachments ~tool_call_id ~execution_id =
    let dated_store_root =
      Workspace.dated_store_root (Mcp_server.workspace_config state)
    in
    List.iter
      (fun attachment_id ->
         push_worker_event
           (Stream_chat_event
              (Keeper_chat_events.Attachment_emitted
                 { attachment_id
                 ; role = Keeper_chat_events.Attachment_tool
                 ; tool_call_id
                 ; caption = None
                 })))
      (tool_result_attachment_ids ~dated_store_root
         ~keeper_name:payload.Server_keeper_chat_request.name ~execution_id)
  in
  let on_tool_stream_observation observation =
    let result =
      match observation with
      | Keeper_hooks_agent_core.Client_reported {attempt; event = Provider_retry retry} ->
        push_worker_event
          (Stream_chat_event (Keeper_chat_events.Provider_retry_observed {attempt; retry}));
        Ok ()
      | Keeper_hooks_agent_core.Runtime_attempt_started
          { runtime_id; lane_attempt_index; _ } ->
        Keeper_stream_media_accum.start_runtime_attempt worker_media_accum;
        let previous_scope =
          Keeper_stream_tool_accum.start_runtime_attempt worker_tool_accum
        in
        push_worker_event
          (Stream_runtime_attempt_started
             (previous_scope, runtime_id, lane_attempt_index));
        Ok ()
      | Keeper_hooks_agent_core.Turn_collected { turn; tool_source_map } ->
        Keeper_stream_tool_accum.seal_turn worker_tool_accum ~turn
          ~tool_source_map
        |> Result.map (List.iter (fun event -> push_worker_event (Stream_chat_event event)))
      | Keeper_hooks_agent_core.Turn_restored { turn; response; tool_source_map } ->
        Keeper_stream_tool_accum.seal_restored_turn worker_tool_accum ~turn
          ~response ~tool_source_map
      | Keeper_hooks_agent_core.Client_reported {attempt; event = Child_content observation} ->
          (* Received child snapshots commit independently of worker queue,
             client disconnect and root lifecycle closure. No chat-bus publish. *)
          Eio.Cancel.protect (fun () ->
            Keeper_child_content_journal.observe child_journal ~attempt observation
            |> Keeper_child_content_journal.report ~keeper_name:payload.Server_keeper_chat_request.name);
          Ok ()
      | Keeper_hooks_agent_core.Client_reported {attempt; event = Native_task bound} ->
          (* Independent receiver journal, including after root stream closure.
             Persistence failure is not a tool occurrence mapping failure.
             The provider-emitted task event must reach the journal and the
             health report even when an operator cancellation lands mid-append. *)
          Eio.Cancel.protect (fun () ->
            Keeper_native_task_journal.observe task_journal ~attempt bound
            |> Keeper_native_task_journal.report ~keeper_name:payload.Server_keeper_chat_request.name);
          Ok ()
      | Keeper_hooks_agent_core.Client_reported
          {event = Native_tool_progress {block_index; tool_call_id; progress}; attempt = _} ->
        push_worker_event (Stream_native_tool_progress
          (Keeper_stream_tool_accum.current_stream_scope worker_tool_accum, block_index, tool_call_id, progress));
        Ok ()
      | Keeper_hooks_agent_core.Client_reported
          {event = Native_tool_completion {block_index; tool_call_id; completion}; attempt = _} ->
        push_worker_event (Stream_native_tool_completion
          (Keeper_stream_tool_accum.current_stream_scope worker_tool_accum, block_index, tool_call_id, completion));
        Ok ()
      | Keeper_hooks_agent_core.Client_reported
          {event = Tool_result {block_index; tool_call_id; execution_id}; attempt = _} ->
        (match Keeper_stream_tool_accum.record_official_execution_id worker_tool_accum
                 ~block_index ~tool_call_id ~execution_id with
         | Error _ as error -> error
         | Ok occurrence ->
           let tool_call_id_opt =
             if String.trim tool_call_id = "" then None else Some tool_call_id
           in
           push_worker_event (Stream_chat_event (Keeper_chat_events.Tool_result_ready
             { occurrence; tool_call_id = Some tool_call_id; execution_id; is_error = None }));
           publish_tool_result_attachments ~tool_call_id:tool_call_id_opt ~execution_id;
           Ok ())
      | Keeper_hooks_agent_core.Turn_closed_without_sources { turn } ->
        Keeper_stream_tool_accum.close_turn_without_sources worker_tool_accum ~turn
    in
    match result with
    | Ok () -> ()
    | Error detail ->
      Log.Keeper.warn ~keeper_name:payload.Server_keeper_chat_request.name
        "keeper chat tool stream occurrence mapping was rejected: %s"
        detail;
      publish_tool_stream_protocol_error
        Keeper_chat_events.Tool_occurrence_mapping_invalid
        detail;
      (* [Turn_collected] and [Turn_restored] are the final exact
         pre-execution authority. A bad mapping must fail the AfterTurn hook
         before stage_output can dispatch a side effect; warning-only would execute an occurrence the stream
         cannot identify. Official-client [Turn_closed_without_sources] runs
         after its own tool loop, but a contradictory close is still a turn
         protocol failure rather than a state to normalize. *)
      failwith ("tool stream occurrence mapping rejected: " ^ detail)
  in
  let on_tool_result_ready ~tool_call_id ~turn ~planned_index ~execution_id ~is_error =
    match
      Keeper_stream_tool_accum.record_execution_id worker_tool_accum
        ~tool_call_id ~turn ~planned_index ~execution_id
    with
    | Ok occurrence ->
      let tool_call_id =
        if String.trim tool_call_id = "" then None else Some tool_call_id
      in
      push_worker_event
        (Stream_chat_event
           (Keeper_chat_events.Tool_result_ready
              { occurrence; tool_call_id; execution_id; is_error }));
      publish_tool_result_attachments ~tool_call_id ~execution_id
    | Error detail ->
      (* The runtime-aware wrapper invokes this callback only for the exact
         Agent Core candidate attempt whose pre-execution sidecar can satisfy
         the coordinate contract. Official producers use their explicit block
         receipt observation instead. Once an Agent Core tool log committed, a failed
         occurrence join must abort the turn; publishing a diagnostic and
         returning would let chat persistence claim terminal success without
         its canonical execution. *)
      Log.Keeper.warn ~keeper_name:payload.Server_keeper_chat_request.name
        "keeper chat tool execution identity was not joined: %s"
        detail;
      publish_tool_stream_protocol_error
        Keeper_chat_events.Tool_occurrence_mapping_invalid
        detail;
      failwith ("tool execution occurrence join rejected: " ^ detail)
  in
  let approval_gate =
    Server_keeper_chat_request.approval_gate_for_speaker chat_speaker ~create:(fun () ->
      Keeper_tool_approval_gate.create
        ~origin:(Keeper_tool_approval_gate.origin_of_channel ~keeper_name:payload.Server_keeper_chat_request.name continuation_channel)
        ~registry:(Keeper_tool_approval_registry.shared ())
        ~late_approvals:(Keeper_late_approval.shared ())
        ~publish:(fun event -> push_worker_event (Stream_chat_event event))
        ~redact_text:(Keeper_secret_redaction.redact_approval_text redaction)
        ~clock
        ~base_path
        ~keeper_name:payload.Server_keeper_chat_request.name
        ~timeout_sec:Keeper_config.keeper_tool_approval_timeout_sec_opt)
  in
  let accumulated_media_blocks () =
    match
      Keeper_stream_media_accum.to_chat_blocks ~base_dir:base_path
        worker_media_accum
    with
    | [] -> None
    | media_blocks -> Some media_blocks
  in
  (* [err] is [Keeper_request_failure.summary] of the cause its producer
     built. The row carries that text. *)
  let publish_tool_transcript_bindings tool_calls =
    let open Result.Syntax in
    let* run = operation_run in
    let* operation_id = queue_operation_id () in
    let* events =
      Server_keeper_operation_transcript.committed_tool_events ~base_dir:base_path
        ~keeper_name:payload.Server_keeper_chat_request.name ~operation_id ~run tool_calls
    in
    List.iter (fun event -> push_worker_event (Stream_chat_event event)) events;
    Ok ()
  in
  let persist_failure_reply ?failure_kind ?blocks ?turn_ref err =
    (* The failure marker is typed, not an utterance: it renders for the
       operator but does not advance the lane watermark, so the user
       message it failed to answer stays pending for the keeper's next
       turn — and the keeper never reads the error as its own words. Any
       completed media block was already delivered live, so a failure must
       retain it for reload just as a successful terminal does. *)
    Option.iter record_turn_ref turn_ref;
    let blocks =
      match blocks with
      | Some _ -> blocks
      | None -> accumulated_media_blocks ()
    in
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string ChatTransportFailures)
      ~labels:[ ("keeper", payload.Server_keeper_chat_request.name); ("source", chat_source) ]
    ();
    let content = Server_keeper_chat_reply.persisted_error_reply err in
    let tool_calls =
      Keeper_stream_tool_accum.to_tool_calls_for_failure worker_tool_accum
    in
    let persisted =
      append_queued_request_failure_once ~tool_calls ?blocks ?turn_ref ?failure_kind content
    in
    Result.bind persisted (fun () -> publish_tool_transcript_bindings tool_calls)
  in
  (* A turn that the Owner stops, or that an operator interrupt or an
     exception ends, leaves [run_turn] without [persist_failure_reply]: the
     Owner writes its own failure row. The tools it already ran keep their
     rows by the rule a failed turn uses: sealed calls and calls that ran stay,
     the rest of the unsealed provider scope is quarantined. *)
  let persist_ran_tool_calls () =
    let tool_calls =
      Keeper_stream_tool_accum.to_tool_calls_for_failure worker_tool_accum
    in
    Result.map (fun () -> tool_calls) (append_queued_tool_calls_once tool_calls)
  in
  let persist_failed_outcome detail =
    Failed
      { kind = Transcript_persist_failed
      ; detail = Keeper_request_failure.sanitize_person_text detail
      }
  in
  let ended_turn_outcome kind detail =
    match Result.bind (persist_ran_tool_calls ()) publish_tool_transcript_bindings with
    | Ok () -> Failed { kind; detail }
    | Error persist_error -> persist_failed_outcome persist_error
  in
  let run_turn request_sw =
    let start_time = Tool_timing.start () in
        let finish_projection_failure ?turn_ref kind (failure : Keeper_request_failure.t) =
          let detail = Keeper_request_failure.summary failure in
          let failure_kind = Keeper_request_failure.failure_kind failure in
          let persisted = persist_failure_reply ~failure_kind ?turn_ref detail in
          let queued_outcome =
            match persisted with
            | Ok () -> Some (Failed { kind; detail })
            | Error persist_error -> Some (persist_failed_outcome persist_error)
          in
          stage_completion
            (Completion_terminal
               { status = Server_keeper_chat_reply.Stream_error (Keeper_chat_notice.of_request failure); body = detail; queued_outcome });
          Tool_result.error
            ~failure_class:Tool_result.Runtime_failure
            ~tool_name:"masc_keeper_msg"
            ~start_time
            detail
        in
        let operation_id, admission_token, input_writers, input_marker, chat_writer =
          match submission with
          | Owner_operation
              { operation_id; admission_token; input_writers; input_marker; chat_writer; _ } ->
            operation_id, admission_token, input_writers, input_marker, chat_writer
        in
        let payload_identity =
          let direct_target =
            Keeper_invocation_contract.direct_message_target_name direct_message
          in
          if String.equal payload.Server_keeper_chat_request.name direct_target && String.trim payload.Server_keeper_chat_request.name <> ""
          then Ok ()
          else
            Error
              { Keeper_request_failure.cause =
                  Keeper_request_failure.Chat_identity_mismatch
              }
        in
        (* Whether a keeper can take a turn lives in the registry, not on
           disk. [ensure_keeper_exists] downstream reads meta, which an
           unregistered keeper still has, so the user row committed first and
           the turn then failed on the registry miss — and the raw
           [keeper_turn_resources_unavailable] payload was what the person saw
           in their own chat, stored durably beside their message (#25529).
           A missing process-local entry covers both the brief pre-autoboot
           window and a stopped keeper, so the response names only that
           observed fact and offers both retry and start. *)
        let keeper_is_registered =
          if Keeper_registry.is_registered ~base_path payload.Server_keeper_chat_request.name
          then Ok ()
          else
            Error
              { Keeper_request_failure.cause =
                  Keeper_request_failure.Keeper_not_registered { keeper = payload.Server_keeper_chat_request.name }
              }
        in
        let operation_prepare =
          Result.bind keeper_is_registered (fun () ->
            Result.bind payload_identity (fun () ->
              append_queued_user_row_once ()
              |> Result.map_error (fun detail ->
                   { Keeper_request_failure.cause =
                       Keeper_request_failure.User_row_unpersisted { detail }
                   })))
        in
        let dispatch_result =
          match operation_prepare with
          | Error _ as error -> error
          | Ok () ->
           (try
            let result =
              Server_keeper_chat_reply.execute_keeper_stream_tool_streaming
                ~sw:request_sw
                ~clock
                state ~agent_name ~message:direct_message
                ~input_speaker:(Server_keeper_chat_request.input_speaker_of_request ~chat_writer payload) ~chat_writer
                ~input_writers ~input_marker ~on_event
                ~on_tool_stream_observation
                ~on_tool_result_ready
                ?approval_gate
                ~continuation_channel ~on_text_delta:(fun _ -> ())
                ~operation_id ~admission_token
            in
            Ok result
          with
          | Eio.Cancel.Cancelled _ as e -> raise e
          | exn ->
              let exn_repr = Printexc.to_string exn in
              Log.Keeper.warn "keeper_stream: streaming dispatch raised: %s" exn_repr;
              (* A second non-streaming dispatch is a distinct asynchronous
                 turn whose submission acknowledgement returns before its
                 events. Retrying here can duplicate provider/tool effects,
                 while the outer transcript has already consumed its
                 accumulator. Terminalize the original streaming attempt;
                 [persist_failure_reply] retains sealed call evidence and media
                 already completed, while quarantining the failed unsealed
                 provider scope. *)
              Error
                { Keeper_request_failure.cause =
                    Keeper_request_failure.Raised
                      { site = Keeper_request_failure.Stream_streaming_call
                      ; exn = exn_repr
                      }
                })
        in
        match dispatch_result with
        | Ok { Server_keeper_chat_reply.disposition = (Tool_result.Completed () | Tool_result.Deferred ())
             ; body; reply_capture; _ } ->
          (match Server_keeper_chat_reply.canonical_reply_payload_of_body ~redact_text body with
           | Error error ->
             let detail = Server_keeper_chat_reply.canonical_reply_payload_error_to_string error in
             let internal_detail =
               match error with
               | Server_keeper_chat_reply.Malformed_reply_json { parser_detail } ->
                 redact_text parser_detail
               | Server_keeper_chat_reply.Reply_payload_not_object
               | Server_keeper_chat_reply.Missing_payload_field _
               | Server_keeper_chat_reply.Duplicate_payload_field _
               | Server_keeper_chat_reply.Invalid_payload_field_type _
               | Server_keeper_chat_reply.Unknown_turn_outcome
               | Server_keeper_chat_reply.Invalid_turn_ref
               | Server_keeper_chat_reply.Invalid_external_effect_target _ -> detail
             in
             Log.Keeper.error
               "keeper_stream: canonical terminal projection rejected keeper=%s error=%s"
               payload.Server_keeper_chat_request.name
               internal_detail;
             let turn_ref = Server_keeper_chat_reply.turn_ref_of_body_opt body in
             finish_projection_failure
               ?turn_ref
               Stream_projection_failed
               { Keeper_request_failure.cause =
                   Keeper_request_failure.Reply_contract_rejected
                     { field = Server_keeper_chat_reply.reply_contract_field_of_payload_error error; detail }
               }
           | Ok canonical_reply ->
            let payload_json_opt = Some canonical_reply.Server_keeper_chat_reply.payload_json in
            let body = canonical_reply.Server_keeper_chat_reply.poll_body in
            let turn_ref = Some canonical_reply.Server_keeper_chat_reply.turn_ref in
            Option.iter record_turn_ref turn_ref;
            let visible_reply = canonical_reply.Server_keeper_chat_reply.visible_reply in
            (* Attach any generated media (accumulated from
               this turn's stream) as reload-visible chat blocks so a dashboard
               reload shows media-only replies too, not just text-bearing
               replies. *)
            let blocks =
              Server_keeper_chat_reply.persisted_reply_blocks ~reply:visible_reply
                ~turn_outcome:canonical_reply.Server_keeper_chat_reply.turn_outcome
                (accumulated_media_blocks ())
            in
            let has_visible_blocks = Option.is_some blocks in
            (match
               Server_keeper_chat_reply.direct_reply_terminal_error ~has_visible_blocks payload_json_opt
                 visible_reply
             with
             | Some cause ->
                 let failure = { Keeper_request_failure.cause } in
                 let err = Keeper_request_failure.summary failure in
                 let failure_kind = Keeper_request_failure.failure_kind failure in
                 let queued_outcome =
                   match persist_failure_reply ~failure_kind ?turn_ref err with
                   | Ok () -> Some (Failed { kind = Turn_failed; detail = err })
                   | Error persist_error ->
                     Some (persist_failed_outcome persist_error)
                 in
                 stage_completion
                   (Completion_terminal
                      { status = Server_keeper_chat_reply.Stream_error (Keeper_chat_notice.of_request failure)
                      ; body = err
                      ; queued_outcome
                      });
                 Tool_result.error
                   ~failure_class:Tool_result.Runtime_failure
                   ~tool_name:"masc_keeper_msg"
                   ~start_time
                   err
             | None ->
                 let tool_calls =
                   Keeper_stream_tool_accum.to_tool_calls worker_tool_accum
                 in
                 let persist_assistant_reply ?reply_capture ~assistant_content () =
                   append_queued_assistant_once
                     ~content:assistant_content
                     ~tool_calls
                     ?blocks
                     ?turn_ref
                     ?reply_capture
                     ()
                 in
                 let persist_tool_calls_only () =
                   if tool_calls = []
                   then Ok ()
                   else append_queued_tool_calls_once ?turn_ref tool_calls
                 in
                 let delivered_after_persist persisted =
                   match
                     committed_delivery_outcome ~turn_ref persisted
                   with
                   | Ok queued_outcome ->
                       Result.map
                         (fun () -> Some queued_outcome)
                         (publish_tool_transcript_bindings tool_calls)
                   | Error _ as error -> error
                 in
                 let turn_outcome = canonical_reply.Server_keeper_chat_reply.turn_outcome in
                 let hand_over () =
                   Result.bind (persist_tool_calls_only ()) (fun () ->
                     Result.map
                       (fun () ->
                          Some
                            (Handed_over
                               { outcome_ref =
                                   Ids.Turn_ref.to_string
                                     canonical_reply.Server_keeper_chat_reply.turn_ref
                               }))
                       (publish_tool_transcript_bindings tool_calls))
                 in
                 let delivery_result =
                   match pending_direct_continuation () with
                   | Error detail -> Error detail
                   | Ok (Some _) ->
                     (match turn_outcome with
                      | Keeper_turn_outcome.Handed_to_next_turn ->
                        (* The stored wait stands until the Owner settles the
                           request, so this end can meet it here. *)
                        hand_over ()
                      | Keeper_turn_outcome.Awaiting_gate_approval
                        when String.trim visible_reply <> "" ->
                        (* The person was told something. With no row of it the
                           request still looks unanswered, and an autonomous
                           turn answers it a second time before the decision
                           arrives. *)
                        append_queued_words_before_waiting_once ~content:visible_reply
                          ~turn_ref:canonical_reply.Server_keeper_chat_reply.turn_ref
                          ~tool_calls ?blocks ()
                        |> delivered_after_persist
                      | Keeper_turn_outcome.Awaiting_gate_approval
                      | Keeper_turn_outcome.Continuation_checkpoint
                      | Keeper_turn_outcome.Input_restart
                      | Keeper_turn_outcome.Terminal_effect_settled
                      | Keeper_turn_outcome.Visible_reply
                      | Keeper_turn_outcome.No_visible_reply ->
                        persist_tool_calls_only () |> delivered_after_persist)
                   | Ok None ->
                   let spoken =
                     if String.trim visible_reply = "" then None else Some visible_reply
                   in
                   match turn_outcome, spoken with
                   | Keeper_turn_outcome.Handed_to_next_turn, _ -> hand_over ()
                   | ( ( Keeper_turn_outcome.Continuation_checkpoint
                       | Keeper_turn_outcome.Input_restart
                       | Keeper_turn_outcome.Awaiting_gate_approval
                       | Keeper_turn_outcome.Terminal_effect_settled ) as
                       control_outcome )
                   , spoken -> (
                       (* [persisted_reply_blocks] always returns [Some _] for
                          [Continuation_checkpoint] (a typed status block), so
                          [has_visible_blocks] is always true for it: a
                          checkpoint turn always persists a delivered assistant
                          row plus the status block — including turns that also
                          produced tool calls and turns carrying a
                          direct-delivery checkpoint. There is no
                          tool-calls-only or user-only continuation path.

                          What the row carries is [control_turn_delivery]'s
                          answer, so the words survive here and in its tests
                          together. *)
                       match
                         control_turn_delivery ~turn_outcome:control_outcome
                           ~spoken
                       with
                       | `Assistant_row assistant_content ->
                           persist_assistant_reply ~assistant_content ()
                           |> delivered_after_persist
                       | `Tool_calls_only ->
                           Result.bind
                             (persist_tool_calls_only ())
                             (fun () ->
                                Result.map
                                  (fun () -> Some (queued_delivery_outcome_of_turn_ref turn_ref))
                                  (publish_tool_transcript_bindings tool_calls)))
                   | Keeper_turn_outcome.No_visible_reply, _
                   | Keeper_turn_outcome.Visible_reply, None ->
                       (match
                          empty_reply_delivery_plan ~has_visible_blocks
                            ~has_tool_calls:(tool_calls <> [])
                        with
                        | `Visible_blocks ->
                          persist_assistant_reply ~assistant_content:"" ()
                          |> delivered_after_persist
                        | `Tool_calls_only ->
                          Result.bind
                            (persist_tool_calls_only ())
                            (fun () ->
                               Result.map
                                 (fun () -> Some (queued_delivery_outcome_of_turn_ref turn_ref))
                                 (publish_tool_transcript_bindings tool_calls))
                        | `Failure ->
                          let failure =
                            { Keeper_request_failure.cause =
                                Keeper_request_failure.No_visible_reply
                                  { stage = Keeper_request_failure.Queued_delivery
                                  ; had_blocks = has_visible_blocks
                                  }
                            }
                          in
                          let detail = Keeper_request_failure.summary failure in
                          let failure_kind = Keeper_request_failure.failure_kind failure in
                          persist_failure_reply ~failure_kind ?turn_ref detail
                          |> Result.map (fun () ->
                                 Some (Failed { kind = No_visible_reply; detail })))
                   | Keeper_turn_outcome.Visible_reply, Some visible_reply ->
                       let turn_ref = canonical_reply.Server_keeper_chat_reply.turn_ref in
                       let reply_capture =
                         match reply_capture with
                         | Some proof when Ids.Turn_ref.equal proof.turn_ref turn_ref -> proof
                         | Some _ ->
                           Log.Keeper.warn "Keeper reply capture turn differs from delivered turn";
                           { Keeper_reply_capture.turn_ref; availability = Unobserved }
                         | None ->
                           { Keeper_reply_capture.turn_ref; availability = Unobserved }
                       in
                       persist_assistant_reply ~reply_capture ~assistant_content:visible_reply ()
                       |> delivered_after_persist
                 in
                 (match delivery_result with
                  | Error persist_error ->
                      let persist_error =
                        Keeper_request_failure.sanitize_person_text persist_error
                      in
                      let queued_outcome =
                        Some (persist_failed_outcome persist_error)
                      in
                      stage_completion
                        (Completion_terminal
                           { status = Server_keeper_chat_reply.Stream_error (Server_keeper_chat_reply.projection_failure_issue canonical_reply)
                           ; body = persist_error
                           ; queued_outcome
                           });
                      Tool_result.error
                        ~failure_class:Tool_result.Runtime_failure
                        ~tool_name:"masc_keeper_msg"
                        ~start_time
                        persist_error
                  | Ok queued_outcome ->
                   (match queued_outcome with
                  | Some (Failed { kind; detail }) ->
                      let issue =
                        match kind with
                        | Turn_cancelled -> Keeper_chat_notice.interrupted
                        | Transcript_persist_failed -> Keeper_chat_notice.uncertain
                        | Turn_failed | No_visible_reply | Missing_turn_ref | Stream_projection_failed ->
                          Keeper_chat_notice.unspecified
                      in
                      stage_completion
                        (Completion_terminal
                           { status = Server_keeper_chat_reply.Stream_error issue
                           ; body = detail
                           ; queued_outcome
                      });
                      Tool_result.error
                        ~failure_class:Tool_result.Runtime_failure
                        ~tool_name:"masc_keeper_msg"
                        ~start_time
                        detail
                  | Some (Delivered _ | Handed_over _) | None ->
                      stage_completion
                        (Completion_terminal
                           { status = Server_keeper_chat_reply.Stream_done canonical_reply
                           ; body
                           ; queued_outcome
                           });
                      (match payload_json_opt with
                       | Some data ->
                           Tool_result.make_ok
                             ~tool_name:"masc_keeper_msg"
                             ~start_time
                             ~data
                             ()
                       | None ->
                           Tool_result.ok
                             ~tool_name:"masc_keeper_msg"
                             ~start_time
                             body)))))
        | Ok { Server_keeper_chat_reply.disposition = Tool_result.Failed dispatch_failure_class
             ; body = err; terminal_failure; _ } ->
            let failure_kind, turn_ref, issue =
              match terminal_failure with
              | Some (failure, turn_ref) ->
                Keeper_request_failure.failure_kind failure, turn_ref, Keeper_chat_notice.of_request failure
              | None ->
                let fallback_kind, issue =
                  match dispatch_failure_class with
                  | Tool_result.Operator_cancelled ->
                    Keeper_request_failure.Failure_kind.Cancelled, Keeper_chat_notice.interrupted
                  | Tool_result.Dependency_unavailable
                  | Tool_result.Policy_rejection
                  | Tool_result.Runtime_failure
                  | Tool_result.Workflow_rejection ->
                    Keeper_request_failure.Failure_kind.No_answer, Keeper_chat_notice.unspecified
                in
                fallback_kind, None, issue
            in
            let persisted = persist_failure_reply ~failure_kind ?turn_ref err in
            let queued_outcome =
              match persisted with
              | Ok () ->
                (* #28810 / #28868 review P0: the dispatch classifies an
                   operator interrupt as [Operator_cancelled]; every other
                   failure class stays a crash-shaped [Turn_failed]. *)
                let kind =
                  match dispatch_failure_class with
                  | Tool_result.Operator_cancelled -> Turn_cancelled
                  | Tool_result.Dependency_unavailable
                  | Tool_result.Policy_rejection
                  | Tool_result.Runtime_failure
                  | Tool_result.Workflow_rejection -> Turn_failed
                in
                Some (Failed { kind; detail = err })
              | Error persist_error ->
                Some (persist_failed_outcome persist_error)
            in
            stage_completion
              (Completion_terminal
                 { status = Server_keeper_chat_reply.Stream_error issue; body = err; queued_outcome });
            Tool_result.error
              ~failure_class:dispatch_failure_class
              ~tool_name:"masc_keeper_msg"
              ~start_time
              err
        | Error failure ->
            let err = Keeper_request_failure.summary failure in
            let failure_kind = Keeper_request_failure.failure_kind failure in
            let persisted = persist_failure_reply ~failure_kind err in
            let queued_outcome =
              match persisted with
              | Ok () -> Some (Failed { kind = Turn_failed; detail = err })
              | Error persist_error ->
                Some (persist_failed_outcome persist_error)
            in
            stage_completion
              (Completion_terminal
                 { status = Server_keeper_chat_reply.Stream_error (Keeper_chat_notice.of_request failure); body = err; queued_outcome });
            Tool_result.error
              ~failure_class:Tool_result.Runtime_failure
              ~tool_name:"masc_keeper_msg"
              ~start_time
              err
  in
  let publish_inline_completion () =
    match !staged_completion with
    | Some completion -> publish_completion completion
    | None ->
      let detail =
        "queued Keeper turn ended without staging a terminal projection"
      in
      publish_completion
        (Completion_terminal
           { status = Server_keeper_chat_reply.Stream_error Keeper_chat_notice.unspecified
           ; body = detail
           ; queued_outcome = Some (Failed { kind = Turn_failed; detail })
           })
  in
  let request_id =
    match submission with
    | Owner_operation { execution_sw; operation_id; _ } ->
      (try
         Eio.Fiber.fork ~sw:execution_sw (fun () ->
           (match Eio.Switch.run (fun request_sw -> run_turn request_sw) with
            | _ -> publish_inline_completion ()
            | exception (Eio.Cancel.Cancelled _ as exn) ->
              let bt = Printexc.get_raw_backtrace () in
              (* Cancellation is in flight, so the write runs protected and
                 its commit events are not published: [push_worker_event] can
                 wait for buffer space, and a stop must not wait on a reader.
                 A deadline would not shorten the stop: the store write runs
                 in a systhread that cancellation cannot end once submitted.
                 A failure of the write is logged here and never replaces the
                 cancellation this arm re-raises. *)
              let not_kept detail =
                Log.Keeper.error ~keeper_name:payload.Server_keeper_chat_request.name
                  "keeper_stream: tool rows of the cancelled turn were not kept: %s"
                  detail
              in
              (match Eio.Cancel.protect persist_ran_tool_calls with
               | Ok (_ : Keeper_chat_store.tool_call list) -> ()
               | Error detail -> not_kept detail
               | exception write_exn -> not_kept (Printexc.to_string write_exn));
              Printexc.raise_with_backtrace exn bt
            | exception exn when Keeper_registry_types.is_operator_interrupt exn ->
              (* Typed operator cancellation (#28810): the interrupt fails
                 the turn switch and the [Switch.run] boundary re-raises it
                 here — bare or combined ([Multiple]/[Finally_raised],
                 #28868 review). A cancelled turn, not a crash. *)
              let detail = Keeper_registry_types.operator_interrupt_detail in
              stage_completion
                (Completion_terminal
                   { status = Server_keeper_chat_reply.Stream_error Keeper_chat_notice.interrupted
                   ; body = detail
                   ; queued_outcome = Some (ended_turn_outcome Turn_cancelled detail)
                   });
              publish_inline_completion ()
            | exception exn ->
              let detail =
                Keeper_request_failure.summary
                  { Keeper_request_failure.cause =
                      Keeper_request_failure.Raised
                        { site = Keeper_request_failure.Stream_turn_body
                        ; exn = Printexc.to_string exn
                        }
                  }
              in
              stage_completion
                (Completion_terminal
                   { status = Server_keeper_chat_reply.Stream_error Keeper_chat_notice.unspecified
                   ; body = detail
                   ; queued_outcome = Some (ended_turn_outcome Turn_failed detail)
                   });
              publish_inline_completion ()));
         Some (Keeper_owner.Chat_operation.Operation_id.to_string operation_id)
       with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
         let failure =
           { Keeper_request_failure.cause =
               Keeper_request_failure.Raised
                 { site = Keeper_request_failure.Stream_submit
                 ; exn = Printexc.to_string exn
                 }
           }
         in
         let body = Keeper_request_failure.summary failure in
         let failure_kind = Keeper_request_failure.failure_kind failure in
         let queued_outcome =
           match persist_failure_reply ~failure_kind body with
           | Ok () -> Some (Failed { kind = Turn_failed; detail = body })
           | Error persist_error ->
             Some (persist_failed_outcome persist_error)
         in
         publish_completion
           (Completion_terminal
              { status = Server_keeper_chat_reply.Stream_rejected (Keeper_chat_notice.of_request failure)
              ; body
              ; queued_outcome
              });
         None)
  in
  (match client_disconnects, request_id with
   | None, _ | _, None -> ()
   | Some (disconnect_sw, disconnects), Some request_id ->
       Eio.Fiber.fork ~sw:disconnect_sw (fun () ->
         match
         Eio.Fiber.first
           ~combine:(fun left right ->
             match left, right with
             | `Projection_done, _ | _, `Projection_done -> `Projection_done
             | `Client_disconnected, `Client_disconnected -> `Client_disconnected)
           (fun () ->
               Eio.Stream.take disconnects;
               `Client_disconnected)
             (fun () ->
               Eio.Promise.await stream_projection_done;
               `Projection_done)
         with
         | `Projection_done -> ()
         | `Client_disconnected ->
             if not (Atomic.get terminal_pushed) then begin
               Atomic.set client_disconnected true;
               Log.Keeper.info
                 "keeper_stream: client disconnected keeper=%s request_id=%s; request continues, replay with since_seq"
                 payload.Server_keeper_chat_request.name request_id;
               signal_client_disconnected ()
             end));
  let publish_terminal ~status ?(message = "") () =
    let message = redact_text message in
    let status_label = Server_keeper_chat_reply.keeper_request_terminal_status_to_string status in
    if Server_keeper_chat_reply.keeper_request_terminal_status_is_routine status
    then
      (match request_id with
       | Some request_id ->
         Log.Keeper.info
           "keeper_stream: request terminal keeper=%s request_id=%s status=%s"
           payload.Server_keeper_chat_request.name request_id status_label
       | None ->
         Log.Keeper.info
           "keeper_stream: request terminal before acceptance keeper=%s status=%s"
           payload.Server_keeper_chat_request.name status_label)
    else
      (match request_id with
       | Some request_id ->
         Log.Keeper.warn
           "keeper_stream: request terminal keeper=%s request_id=%s status=%s message=%s"
           payload.Server_keeper_chat_request.name request_id status_label message
       | None ->
         Log.Keeper.warn
           "keeper_stream: request rejected before acceptance keeper=%s status=%s message=%s"
           payload.Server_keeper_chat_request.name status_label message);
      ()
  in
  let next_worker_projection () =
    if Atomic.get client_disconnected
    then `Client_disconnected
    else (
      match Eio.Stream.take_nonblocking worker_events with
      | Some event -> `Worker_event event
      | None ->
        Eio.Fiber.first
          ~combine:(fun left right ->
            match left, right with
            | `Worker_event _, _ -> left
            | _, `Worker_event _ -> right
            | `Completion _, _ -> left
            | _, `Completion _ -> right
            | `Client_disconnected, `Client_disconnected -> `Client_disconnected)
          (fun () -> `Worker_event (Eio.Stream.take worker_events))
          (fun () ->
             let completion_or_disconnect =
               Eio.Fiber.first
                 ~combine:(fun left right ->
                   match left, right with
                   | `Completion _, _ -> left
                   | _, `Completion _ -> right
                   | `Client_disconnected, `Client_disconnected ->
                     `Client_disconnected)
                 (fun () -> `Completion (Eio.Promise.await worker_completion))
                 (fun () ->
                    Eio.Promise.await client_disconnect;
                    `Client_disconnected)
             in
             (completion_or_disconnect
              :> [ `Client_disconnected
                  | `Completion of keeper_stream_completion
                  | `Worker_event of keeper_stream_worker_event
                  ])))
  in
  let quarantine_failed_stream bridge_state reason =
    if not (Keeper_stream_tool_accum.current_scope_is_sealed worker_tool_accum)
    then (
      let failed =
        Keeper_chat_agent_core_stream_bridge.fail_stream bridge_state
          ~reason:(redact_text reason)
      in
      List.iter (Keeper_chat_events.publish events) failed.chat_events)
  in
  (* The bridge redacts one delta at a time, and a secret split between two
     deltas matched neither half, so the journal stored it and every adapter
     published it. Provider events reach the bridge through one stream
     redactor per request instead; it holds back an unfinished line and
     releases it under its own stream scope. *)
  let stream_text = Keeper_stream_text_redaction.Scoped.create redaction in
  let publish_stream_events =
    publish_stream_events ~redact_text ~base_dir:base_path
      ~publish:(Keeper_chat_events.publish events)
  in
  let publish_held_stream_text bridge_state =
    publish_stream_events bridge_state
      (Keeper_stream_text_redaction.Scoped.flush stream_text)
  in
  let rec consume_worker_events bridge_state =
    let projection = next_worker_projection () in
    (* Text the redactor still holds arrived before the request ended or its
       reader left, so it is published before either is handled. *)
    let bridge_state =
      match projection with
      | `Completion _ | `Client_disconnected -> publish_held_stream_text bridge_state
      | `Worker_event _ -> bridge_state
    in
    match projection with
    | `Client_disconnected -> None, None
    | `Worker_event (Stream_event (stream_scope, evt)) ->
        consume_worker_events
          (publish_stream_events bridge_state
             (Keeper_stream_text_redaction.Scoped.on_event stream_text
                ~stream_scope evt))
    | `Worker_event
        (Stream_runtime_attempt_started
           (previous_scope, runtime_id, attempt_index)) ->
        let translated =
          Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
            ~runtime_id ~attempt_index ~previous_scope
            (publish_held_stream_text bridge_state)
        in
        List.iter (Keeper_chat_events.publish events) translated.chat_events;
        consume_worker_events translated.bridge_state
    | `Worker_event (Stream_native_tool_progress (stream_scope, block_index, tool_call_id, progress)) ->
        (* Native side observations are not model-content boundaries. Publishing
           one must not finalize a possibly incomplete secret held by [stream_text]. *)
        let translated = Keeper_chat_agent_core_stream_bridge.progress_native_tool
          ~redact_text ~stream_scope ~block_index ~tool_call_id progress bridge_state in
        List.iter (Keeper_chat_events.publish events) translated.chat_events;
        consume_worker_events translated.bridge_state
    | `Worker_event (Stream_native_tool_completion (stream_scope, block_index, tool_call_id, completion)) ->
        let translated = Keeper_chat_agent_core_stream_bridge.finish_native_tool
          ~redact_text ~stream_scope ~block_index ~tool_call_id completion
          bridge_state in
        List.iter (Keeper_chat_events.publish events) translated.chat_events;
        consume_worker_events translated.bridge_state
    | `Worker_event (Stream_chat_event event) ->
        let bridge_state =
          match event with
          | Keeper_chat_events.Tool_result_ready { occurrence; _ } ->
            Keeper_chat_agent_core_stream_bridge.record_tool_result bridge_state occurrence
          | Keeper_chat_events.Text_message_end | Keeper_chat_events.Agent_core_stream_connected
          | Keeper_chat_events.Agent_core_stream_ping | Keeper_chat_events.Run_started _
          | Keeper_chat_events.Batch_bound _ | Keeper_chat_events.Text_message_start _
          | Keeper_chat_events.Text_delta _ | Keeper_chat_events.External_effect_completed _
          | Keeper_chat_events.Run_finished _ | Keeper_chat_events.Event_error _
          | Keeper_chat_events.Reply_details _ | Keeper_chat_events.Continuation_checkpoint _
          | Keeper_chat_events.Provider_retry_observed _
          | Keeper_chat_events.Agent_core_runtime_attempt_started _
          | Keeper_chat_events.Agent_core_stream_message_start _
          | Keeper_chat_events.Agent_core_stream_message_delta _
          | Keeper_chat_events.Agent_core_stream_message_stop _
          | Keeper_chat_events.Agent_core_content_block_start _
          | Keeper_chat_events.Agent_core_content_block_stop _
          | Keeper_chat_events.Model_content_activity _
          | (Keeper_chat_events.Agent_core_thinking_delta _ | Keeper_chat_events.Agent_core_thinking_snapshot _)
          | Keeper_chat_events.Agent_core_thinking_signature_delta _
          | Keeper_chat_events.Agent_core_media_delta _
          | Keeper_chat_events.Agent_core_stream_protocol_error _
          | Keeper_chat_events.Tool_call_start _ | Keeper_chat_events.Tool_call_admitted _ | Keeper_chat_events.Tool_call_args _
          | Keeper_chat_events.Tool_call_args_snapshot _ | Keeper_chat_events.Tool_call_end _
          | Keeper_chat_events.Native_tool_start _ | Keeper_chat_events.Native_tool_end (_, _)
          | Keeper_chat_events.Native_tool_progress (_, _)
          | Keeper_chat_events.Tool_approval_requested _
          | Keeper_chat_events.Tool_approval_settled _
          | Keeper_chat_events.Tool_transcript_committed _ | Keeper_chat_events.Link_block _
          | Keeper_chat_events.Attachment_emitted _
          | Keeper_chat_events.Image_block _ | Keeper_chat_events.Status_block _
          | Keeper_chat_events.Audio_block _ | Keeper_chat_events.Tool_context_block _ -> bridge_state
        in
        Keeper_chat_events.publish events event;
        consume_worker_events bridge_state
    | `Completion
        (Completion_terminal
        { status = ((Server_keeper_chat_reply.Stream_error issue | Server_keeper_chat_reply.Stream_rejected issue) as status)
        ; body = err
        ; queued_outcome
        }) ->
        let err = redact_text err in
        quarantine_failed_stream bridge_state err;
        publish_terminal ~status:(Server_keeper_chat_reply.Request_stream status) ~message:err ();
        publish_turn_failure events ~issue ~message:err queued_outcome
    | `Completion (Completion_terminal
        { status = (Server_keeper_chat_reply.Stream_done canonical_reply as status); queued_outcome; _ }) -> (
        try
          let visible_reply = canonical_reply.Server_keeper_chat_reply.visible_reply in
          let turn_outcome = canonical_reply.Server_keeper_chat_reply.turn_outcome in
          let projection =
            Keeper_chat_blocks.connector_projection ~turn_outcome ~reply:(Some visible_reply)
          in
          (match projection with
           | (Keeper_chat_blocks.Connector_text text | Connector_waiting_text text)
             when not
                    (Keeper_chat_agent_core_stream_bridge.terminal_message_had_text
                       bridge_state) ->
             Server_keeper_chat_reply.split_keeper_reply_chunks text
             |> List.iter (fun chunk ->
                    Keeper_chat_events.publish events (Text_delta {text=chunk; response=Server_text}))
           | Connector_text _ | Connector_waiting_text _ | Connector_status _
           | Connector_no_visible_reply -> ());
          Keeper_chat_events.publish events
            (Reply_details
               { reply = visible_reply
               ; turn_outcome
               ; turn_ref = canonical_reply.Server_keeper_chat_reply.turn_ref
               ; terminal_stream_scope = Keeper_chat_agent_core_stream_bridge.terminal_text_scope bridge_state
               });
          (match canonical_reply.Server_keeper_chat_reply.external_effect_target with
           | Some target ->
             Keeper_chat_events.publish events
               (External_effect_completed { target })
           | None -> ());
          (match projection with
           | Keeper_chat_blocks.Connector_status { kind } ->
             Keeper_chat_events.publish events (Status_block { kind });
             (match kind with
              | Keeper_chat_blocks.Continuation_checkpoint ->
                Keeper_chat_events.publish events
                  (Continuation_checkpoint
                     { message = visible_reply; request_id })
              | Awaiting_gate_approval -> ())
           | Connector_text _ | Connector_waiting_text _ | Connector_no_visible_reply -> ());
          publish_terminal ~status:(Server_keeper_chat_reply.Request_stream status) ();
          Keeper_chat_events.publish events Text_message_end;
          Keeper_chat_events.publish events (Run_finished { run_id });
          queued_outcome, None
        with
        | Eio.Cancel.Cancelled _ as e -> raise e
        | exn ->
            let issue = Server_keeper_chat_reply.projection_failure_issue canonical_reply in
            let message = redact_text (Printexc.to_string exn) in
            publish_terminal ~status:(Server_keeper_chat_reply.Request_stream (Server_keeper_chat_reply.Stream_error issue)) ~message ();
            publish_turn_failure events ~issue ~message
              (Some (Failed { kind = Stream_projection_failed; detail = message })))
  in
  match consume_worker_events (empty_keeper_stream_bridge_state ~generation:content_generation ()) with
  | outcome ->
      signal_stream_projection_done ();
      outcome
  | exception exn ->
      signal_stream_projection_done ();
      raise exn

let process_single_turn ~batch_binding ~user_row_origin ~submission
    ~state ~clock ~thread_id ~continuation_channel ~closed
    ~client_disconnects
    ~payload ~run_id ~message_id ~agent_name
    ~events =
  process_single_turn_with_outcome_ref
    ~on_turn_ref:None
    ~batch_binding
    ~user_row_origin
    ~submission
    ~state
    ~clock
    ~thread_id
    ~continuation_channel
    ~closed
    ~client_disconnects
    ~payload
    ~run_id
    ~message_id
    ~agent_name
    ~events
  |> fst
