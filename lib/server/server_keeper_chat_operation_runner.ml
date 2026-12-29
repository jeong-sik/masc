(* Durable queue state owns the yield. A display/transcript failure after a
   committed deferral cannot fail_running a Queued row; a stale binding on a
   still-Running row cannot hide a terminal checkpoint-admission failure. *)
let operation_execution_of_outcome ~operation_state ~pending_continuation
    ~(outcome : Server_keeper_chat_turn.queued_turn_outcome) ~delivery =
  (* A state read can itself fail after the turn published its terminal.
     Keep that publication alongside whichever failure the Owner accepts. *)
  let issue =
    match outcome with
    | Failed { issue; _ } -> Some issue
    | Delivered _ | Handed_over _ -> None
  in
  let failed ?outcome_ref kind detail =
    Keeper_operation_runner.Operation_failed { kind; detail; issue; outcome_ref } in
  let once_delivered ~outcome_ref execution =
    match delivery with
    | Ok () -> execution
    | Error detail -> failed ~outcome_ref Keeper_chat_operation.Delivery_failed detail in
  match operation_state () with
  | Error detail -> failed Keeper_chat_operation.Store_unavailable detail
  | Ok Keeper_chat_operation.Queued ->
    (match pending_continuation () with
     | Ok (Some _) -> Keeper_operation_runner.Operation_deferred
     | Error detail -> failed Keeper_chat_operation.Store_unavailable detail
     | Ok None -> failed Keeper_chat_operation.Turn_invariant
         "queued operation has no committed continuation")
  | Ok (Keeper_chat_operation.Running _) ->
    (match outcome with
     | Failed { kind; detail; turn_ref; issue = _ } ->
       failed ?outcome_ref:(Option.map Ids.Turn_ref.to_string turn_ref)
         (Server_keeper_chat_turn.chat_operation_failure_kind_of_queued kind)
         (Server_keeper_chat_turn.queued_turn_failure_kind_to_string kind ^ ": " ^ detail)
     | Delivered { outcome_ref } ->
       once_delivered ~outcome_ref (Keeper_operation_runner.Operation_succeeded { outcome_ref })
     | Handed_over { outcome_ref } ->
       once_delivered ~outcome_ref (Keeper_operation_runner.Operation_handed_over { outcome_ref }))
  | Ok (Keeper_chat_operation.Succeeded _ | Keeper_chat_operation.Failed _ | Keeper_chat_operation.Cancelled _) ->
    failed Keeper_chat_operation.Turn_invariant "claimed operation was already terminal"

(* What a Keeper that asked reads when the request ends this way. *)
let delegate_goes_on_alone =
  "This request ended without an answer. The Keeper goes on with the decision in its next turn, \
   so there is no need to send the request again."

type operation_wire_projection_mode =
  | Adapter_projects
  | Recorder_projects
  | No_observer_projection

let operation_wire_projection_mode_of_channel = function
  | Keeper_continuation_channel.Dashboard _
  | Keeper_continuation_channel.Gate _ -> Adapter_projects
  | Keeper_continuation_channel.Discord _
  | Keeper_continuation_channel.Slack _
  | Keeper_continuation_channel.Telegram _
  | Keeper_continuation_channel.Imessage _
  | Keeper_continuation_channel.Keeper _ -> Recorder_projects
  | Keeper_continuation_channel.Unrouted _ -> No_observer_projection

(* What [read] makes of an operation's journal, or [none] after a warning
   naming [reader] when the journal cannot be read or [read] raises. A
   missing journal is an operation with nothing journaled yet: [none], with
   no warning. Never raises but for cancellation. The journal is read and
   folded as one pool job, so [read] runs on a worker domain: it takes its
   own redaction snapshot there and touches nothing of the caller's. *)
let from_journal ~base_path ~keeper_name ~operation_id ~reader ~none read =
  let path =
    Keeper_chat_event_log.journal_path ~base_dir:base_path ~keeper_name ~operation_id
  in
  let skipped detail =
    Log.Keeper.warn "keeper chat %s skipped operation=%s: %s" reader operation_id detail;
    none
  in
  match
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      Result.map read (Keeper_chat_event_log.read_journal_path_result path))
  with
  | Error Keeper_chat_event_log.Journal_missing -> none
  | Error (Journal_unreadable detail | Journal_corrupt detail) -> skipped detail
  | Error (Journal_unsupported_version version) ->
      skipped (Keeper_chat_event_log.version_mismatch_to_string version)
  | Ok value -> value
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn -> skipped (Printexc.to_string exn)
;;

(* The projection each member's live projection starts from for a turn
   whose first event is [first_seq]: its journal before it, folded as a
   replay folds it. A turn a restart cut left its items open; the new turn's
   Run_started then closes them live with the replay's frames and positions
   (RFC-agui-1-0-conformance D2 「끊긴 item」). Both live paths start here:
   the recorder's observer projection and the Dashboard and Gate adapter.
   The journal holds public content, which the live projections also
   project, so the fold redacts nothing more. *)
let resumed_projections ~base_path ~keeper_name ~first_seq member_ids =
  List.map
    (fun member_id ->
      ( member_id
      , from_journal ~base_path ~keeper_name
          ~operation_id:(Keeper_chat_operation.Operation_id.to_string member_id)
          ~reader:"live projection resume" ~none:Server_keeper_chat_agui_projection.initial
          (Server_keeper_chat_replay.projection_before ~redact_text:Fun.id ~seq:first_seq) ))
    member_ids

let project_and_emit_operation_member ~base_path ~keeper_name ~redact_text ~seq ~ts
    ~member_id projection event =
  let member_event =
    Keeper_chat_operation_batch.event_for_member ~operation_id:member_id event
  in
  let projection, frames =
    Server_keeper_chat_agui_projection.project
      ~base_path ~seq ~timestamp:ts ~redact_text projection member_event
  in
  let operation_id = Keeper_chat_operation.Operation_id.to_string member_id in
  List.iter (fun (position, event) ->
    Keeper_chat_broadcast.operation_event
      ~keeper_name ~operation_id ~position:(Some position) ~event;
    Server_keeper_chat_live_sinks.publish_operation_live_event
      ~base_path ~keeper_name ~operation_id ~position:(Some position) event)
    frames;
  projection

(* An event's frames go into every observer's queue without suspending, and a
   queue that holds [Sse.stream_capacity] of them disconnects its observer.
   Events come in batches of any size, so the fibers that empty those queues
   get a turn after each event. An observer they cannot keep up for is still
   disconnected. *)
let let_observers_take = Eio.Fiber.yield

let create_operation_event_bus ~sw ~base_path ~keeper_name ~continuation_channel
    ~first_seq ?now ~journals () =
  let journal_redaction = Keeper_secret_redaction.snapshot_waiting ~base_path ~keeper_name in
  let projection_mode = operation_wire_projection_mode_of_channel continuation_channel in
  (* Only the bus's recorder touches this, one batch at a time, after every
     member journal holds the batch. *)
  let observer_projections =
    ref
      (match projection_mode with
       | Recorder_projects ->
         resumed_projections ~base_path ~keeper_name ~first_seq (List.map fst journals)
       | Adapter_projects | No_observer_projection -> [])
  in
  let emit_to_observers ~seq ~ts public_event =
    (* [public_event] is already redacted via [Keeper_chat_events.public_content],
       so projection keeps [Fun.id] and isolates each member so an observer
       projection failure cannot interrupt journaling or connector delivery. *)
    observer_projections :=
      List.map (fun (member_id, projection) ->
        match
          project_and_emit_operation_member ~base_path ~keeper_name
            ~redact_text:Fun.id ~seq ~ts ~member_id projection public_event
        with
        | next_projection -> member_id, next_projection
        | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
        | exception exn ->
          Log.Keeper.warn ~keeper_name
            "keeper_stream: observer projection failed operation=%s seq=%d: %s"
            (Keeper_chat_operation.Operation_id.to_string member_id)
            seq
            (Printexc.to_string exn);
          member_id, projection)
        !observer_projections
  in
  let with_event transform (published : Keeper_chat_events.published) =
    { published with event = transform published.event }
  in
  (* One worker job masks the batch, encodes each member's lines and appends
     them: an event can hold a whole tool result. *)
  let journal_batch batch =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let redact_text = Keeper_secret_redaction.redact_text journal_redaction in
      let public_batch =
        List.map
          (with_event (fun event ->
             Keeper_chat_events.mask_approval_values journal_redaction event
             |> Keeper_chat_events.public_content ~redact_text))
          batch
      in
      List.iter (fun (operation_id, journal) ->
        Keeper_chat_event_log.append_batch journal
          (List.map
             (with_event (Keeper_chat_operation_batch.event_for_member ~operation_id))
             public_batch))
        journals;
      public_batch)
  in
  let record batch =
    let public_batch = journal_batch batch in
    match projection_mode with
    | Adapter_projects | No_observer_projection -> ()
    | Recorder_projects ->
      List.iter
        (fun ({ seq; ts; event } : Keeper_chat_events.published) ->
           emit_to_observers ~seq ~ts event;
           let_observers_take ())
        public_batch
  in
  Keeper_chat_events.create ~first_seq ?now ~recorder:{ sw; record } ()

type claimed_run =
  { journals : (Keeper_chat_operation.Operation_id.t * Keeper_chat_event_log.journal) list
  ; first_seq : int  (* The number of this run's first event in [journals]. *)
  ; run : Server_keeper_operation_transcript.run
  ; after_cut_run : Keeper_chat_tool_trail.cut_call list option
      (* Some when the run takes its input again: the calls that were cut. *)
  }

(* The calls that the end of the process cut, for the run that takes the input
   again. The model wrote their arguments in a turn the journal does not name.
   After a clear they can hold what others wrote in the conversation that
   ended, so those writers go on the session record before the calls are told. *)
let cut_calls ~(config : Workspace.config) ~keeper_name ~operation_id =
  let open Result.Syntax in
  let base_path = config.base_path in
  let* trail =
    Keeper_chat_failure_projection.journal_trail ~base_path ~keeper_name
      ~operation_id:(Keeper_chat_operation.Operation_id.to_string operation_id)
  in
  match Keeper_chat_tool_trail.cut_calls trail with
  | [] -> Ok []
  | _ :: _ as calls ->
    let* meta = Keeper_meta_store.read_meta config keeper_name in
    let* meta = Option.to_result meta ~none:"the Keeper of a cut run has no saved metadata" in
    let+ () =
      Keeper_session_record.enter_read_back
        (Keeper_session_record.place ~base_path ~keeper_name)
        ~trace_id:meta.runtime.trace_id
        [ { Keeper_session_record.turn = None; chat_at = None } ]
    in
    calls

(* Which run of its request a claim starts. Read before the turn is dispatched:
   the dispatch changes both the stored continuation and the call. *)
let claimed_run ~(config : Workspace.config) ~keeper_name ~operation_id ~pending_continuation
    member_ids =
  let open Result.Syntax in
  let base_path = config.base_path in
  (* Every request keeps its request-bound live and replay journal.
     Dashboard and Gate project AG-UI frames on their adapter
     subscriber; connector and Keeper-delegate channels consume the
     bus for their own delivery and project observer AG-UI frames
     in the bus's recorder, right after each journal append. *)
  let journals =
    List.map
      (fun member_id ->
        ( member_id
        , Keeper_chat_event_log.open_journal ~base_dir:base_path ~keeper_name
            ~operation_id:(Keeper_chat_operation.Operation_id.to_string member_id) () ))
      member_ids
  in
  let* pending = pending_continuation () in
  let read_result result =
    Result.map_error
      (function
        | Keeper_chat_event_log.Journal_missing -> "operation journal disappeared"
        | Journal_unreadable detail | Journal_corrupt detail -> detail
        | Journal_unsupported_version version ->
          Keeper_chat_event_log.version_mismatch_to_string version)
      result
  in
  let runs () =
    (match
       Keeper_chat_event_log.read_journal_path_result
         (Keeper_chat_event_log.journal_path ~base_dir:base_path ~keeper_name
            ~operation_id:(Keeper_chat_operation.Operation_id.to_string operation_id))
     with
     | Error Keeper_chat_event_log.Journal_missing -> Ok []
     | ( Ok _
       | Error
           ( Keeper_chat_event_log.Journal_unreadable _
           | Keeper_chat_event_log.Journal_corrupt _
           | Keeper_chat_event_log.Journal_unsupported_version _ ) ) as journal ->
       read_result journal)
    |> Result.map Keeper_chat_runs.of_journal
  in
  let* first_seq =
    List.fold_left
      (fun highest (_, journal) ->
        let* highest = highest in
        let+ next = Keeper_chat_event_log.next_sequence journal |> read_result in
        max highest next)
      (Ok 0) journals
  in
  let* native_call =
    Keeper_owner_registry.direct_native_call ~base_path ~keeper_name ~operation_id
    |> Result.map_error Keeper_owner_registry.command_error_to_string
  in
  let* run =
    Server_keeper_operation_transcript.run_of_claim ~first_seq ~runs ~pending ~native_call
  in
  let+ after_cut_run =
    if Server_keeper_operation_transcript.takes_its_input_again run
    then Result.map Option.some (cut_calls ~config ~keeper_name ~operation_id)
    else Ok None
  in
  { journals; first_seq; run; after_cut_run }

(* A run whose process died left its calls only in the journal of each request
   it ran for. [keep] writes the rows of one request. *)
let keep_calls_of_cut_runs ~keeper_name ~keep operations =
  List.iter
    (fun (operation : Keeper_chat_operation.t) ->
      let operation_id = Keeper_chat_operation.Operation_id.to_string operation.operation_id in
      let kept =
        let open Result.Syntax in
        let* request_id = Keeper_chat_delivery_identity.Request_id.of_string operation_id in
        let* (source : Keeper_chat_operation_payload.decoded_source) =
          Keeper_chat_operation_payload.source_of_json operation.source in
        keep ~operation_id:request_id ~surface:source.surface
          ~conversation_id:source.conversation_id
      in
      Result.iter_error
        (fun detail ->
          Log.Keeper.error ~keeper_name
            "tool rows of the cut runs of operation %s were not kept: %s" operation_id detail)
        kept)
    operations

let operation_executor ~state ~clock ~turn_reactions : Keeper_operation_runner.operation_executor =
  let base_path = (Mcp_server.workspace_config state).base_path in
  fun ~sw ~keeper_name ~claim ->
  let failed ?outcome_ref kind detail =
    Keeper_operation_runner.Operation_failed { kind; detail; issue = None; outcome_ref }
  in
  let execute_admitted admission_token =
    match claim () with
    | Error error ->
      failed Keeper_chat_operation.Store_unavailable (Keeper_owner_error.error_to_string error)
    | Ok None ->
      failed
        Keeper_chat_operation.No_queued_operation
        "Owner FIFO head disappeared before claim"
    | Ok (Some operation) ->
      (match Keeper_owner_registry.batch_operations
        ~base_path:(Mcp_server.workspace_config state).base_path ~keeper_name operation.operation_id with
       | Error error -> failed Keeper_chat_operation.Store_unavailable
           (Keeper_owner_registry.command_error_to_string error)
       | Ok batch_members ->
      Server_slack_turn_reactions.project turn_reactions ~keeper_name batch_members;
      (* A turn without its mark does not run: its host lines could not be
         told from a writer's. *)
      (match Server_keeper_chat_operation_input.input_marker_of_operation ~base_path operation.operation_id with
       | Error detail -> failed Keeper_chat_operation.Store_unavailable detail
       | Ok input_marker ->
      (* Who wrote the message is read once for this turn, from the head:
         it opens the turn and builds every member's speaker. *)
      (match Server_keeper_chat_operation_input.operation_chat_writer ~clock ~keeper_name operation.source with
       | Error error ->
         let kind, detail = Server_keeper_chat_operation_input.operation_payload_failure error in
         failed kind detail
       | Ok (route, chat_writer) ->
      let pending_continuation () =
        Keeper_direct_gate_continuation.pending
          ~base_path:(Mcp_server.workspace_config state).base_path
          ~keeper_name ~operation_id:operation.operation_id
      in
      (* Select the admitted writer's channel route before recording user text. *)
      (match
         Server_connector_path.open_turn ~config:(Mcp_server.workspace_config state)
           ~keeper_name ~route ~chat_writer ~pending_continuation batch_members
       with
       | Error (Server_connector_path.Writer_refused Invocation_not_allowed) ->
         failed Keeper_chat_operation.Invalid_input "the queued writer is no longer admitted"
       | Error (Server_connector_path.Writer_refused Authorization_uncertain) ->
         failed Keeper_chat_operation.Store_unavailable "could not establish the queued writer"
       | Error (Server_connector_path.No_connector_path detail) ->
         Server_slack_turn_reactions.tell turn_reactions ~keeper_name operation
           Server_connector_path.no_connector_path_notice;
         failed Keeper_chat_operation.Invalid_input detail
       | Error (Server_connector_path.Continuation_unread detail) ->
         failed Keeper_chat_operation.Store_unavailable detail
       | Ok () ->
      (match Server_keeper_chat_operation_input.persist_batch_user_rows ~base_dir:(Mcp_server.workspace_config state).base_path ~keeper_name ~input_marker ~chat_writer batch_members with
       | Error detail -> failed Keeper_chat_operation.Delivery_failed detail
       | Ok batch_inputs ->
      let member_ids = List.map (fun (member : Keeper_chat_operation.t) -> member.operation_id) batch_members in
      (match operation.input with
       | None ->
         failed
           Keeper_chat_operation.Invalid_input
           "Running Keeper chat operation has no execution input"
       | Some input ->
         (match
            claimed_run ~config:(Mcp_server.workspace_config state) ~keeper_name
              ~operation_id:operation.operation_id ~pending_continuation member_ids
          with
          | Error detail -> failed Keeper_chat_operation.Store_unavailable detail
          | Ok { journals; first_seq; run; after_cut_run } ->
         (match
            Server_keeper_chat_operation_input.operation_payload_of_json ~connector_source:(base_path, clock)
              ?batch:batch_inputs
              ~received_at:operation.created_at
              ~after_cut_run
              ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
              ~keeper_name
              ~operation_id:operation.operation_id
              ~input_marker
              ~chat_writer
              ~source:operation.source
              ~input ()
          with
          | Error error ->
            let kind, detail = Server_keeper_chat_operation_input.operation_payload_failure error in
            failed kind detail
          | Ok operation_payload ->
            let payload = operation_payload.Server_keeper_chat_operation_input.payload in
            let operation_id =
              Keeper_owner.Chat_operation.Operation_id.to_string operation.operation_id
            in
            let events =
              create_operation_event_bus ~sw ~base_path ~keeper_name
                ~continuation_channel:operation_payload.Server_keeper_chat_operation_input.source.continuation_channel
                ~first_seq ~journals ()
            in
            let handover = Server_keeper_chat_handover.create () in
            (* One adapter owns the turn. Buffer only its typed upload
               receipts and publish them with the frozen owner and segment. *)
            let uploads = ref [] in
            let on_upload group = uploads := group :: !uploads in
            let observe_reply ?(failed = fun _ -> External_activity.Unconfirmed) channel =
              let observe =
                External_activity_capture.chat ~base_path ~keeper:keeper_name
                  ?room:(External_activity_capture.room operation_payload.Server_keeper_chat_operation_input.source.surface)
                  ~key:(External_activity_capture.reply_key ~operation_id ~first_seq) channel in
              fun ~answer result ->
                (* The operation writes its answer to the conversation once,
                   under this id and the answer's turn; the timeline reads the
                   text from there. A status sent while the operation waits is
                   not that answer, so it points at nothing. *)
                let source =
                  Option.map (fun turn ->
                    External_activity.Operation_reply
                      { operation_id; turn_ref = Ids.Turn_ref.to_string turn })
                    answer
                in
                observe ?source ~uploads:(List.rev !uploads)
                  (External_activity.Reply
                    (match result with Ok () -> Confirmed | Error error -> failed error))
            in
            let observe_connector_reply =
              observe_reply ~failed:(function
                | Connector_laws.Nothing_visible -> External_activity.Not_sent
                | Possibly_visible -> External_activity.Unconfirmed)
            in
            let settle_delivery = Server_keeper_chat_handover.settle handover in
            let no_terminal_before_close =
              "Keeper turn closed its event bus without a terminal event"
            in
            (* Whatever ends an adapter — a terminal event, a failure, or an
               operator interrupt — it declares its departure on the way out,
               and the bus stops suspending the publisher on a full window.
               That is what lets an adapter return as soon as it is done
               instead of reading events it does not want. [reader_gone]
               suspends nowhere, so the cancelled arm reaches it too. *)
            let fork_adapter run =
              Eio.Fiber.fork ~sw (fun () ->
                Fun.protect
                  ~finally:(fun () -> Keeper_chat_events.reader_gone events)
                  (fun () ->
                     match run () with
                     | () -> ()
                     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
                     | exception exn ->
                       settle_delivery (Error (Printexc.to_string exn))))
            in
            (match operation_payload.Server_keeper_chat_operation_input.source.continuation_channel with
             | Keeper_continuation_channel.Dashboard _
             | Keeper_continuation_channel.Gate _ ->
               fork_adapter (fun () ->
                 let redaction =
                   Keeper_secret_redaction.snapshot_waiting
                     ~base_path:(Mcp_server.workspace_config state).base_path
                     ~keeper_name
                 in
                 let redact_text = Keeper_secret_redaction.redact_text redaction in
                 let rec loop ~terminal_seen projections =
                   match Keeper_chat_events.subscribe_published events with
                   | Keeper_chat_events.Closed ->
                     if not terminal_seen then settle_delivery (Error no_terminal_before_close)
                   | Keeper_chat_events.Next { Keeper_chat_events.seq; ts; event } ->
                   let event = Keeper_chat_events.mask_approval_values redaction event in
                   let projections = List.map (fun (member_id, projection) ->
                     member_id,
                     project_and_emit_operation_member ~base_path ~keeper_name
                       ~redact_text ~seq ~ts ~member_id projection event) projections in
                   let is_terminal = Keeper_chat_run_signal.is_terminal event in
                   if is_terminal && not terminal_seen then settle_delivery (Ok ());
                   let_observers_take ();
                   loop ~terminal_seen:(terminal_seen || is_terminal) projections
                 in
                 loop ~terminal_seen:false
                   (resumed_projections ~base_path ~keeper_name ~first_seq member_ids))
             | Keeper_continuation_channel.Discord
                 { channel_id; parent_channel_id; guild_id; reply_to_message_id; _ } ->
               (match Env_config_discord.bot_token_opt () with
                | Some token ->
                  fork_adapter (fun () ->
                    let config = Mcp_server.workspace_config state in
                    let release_reply =
                      Keeper_connector_answer.release_draft
                        ~ground:(fun () -> Patchbay_walk_host.live_ground ~config)
                        ~config ~keeper_name ~chat_writer ~operation_id
                        ~message:payload.Server_keeper_chat_request.message
                        ~route:operation_payload.Server_keeper_chat_operation_input.source.continuation_channel
                    in
                    Keeper_chat_discord.adapter_loop ?release_reply ~base_path ~keeper_name ~parent_channel_id ~guild_id
                      ~on_upload ~on_visible_reply:(observe_connector_reply (Discord { guild_id }))
                      ~clock
                      ~token
                      ~channel_id
                      ?reply_to_message_id
                      ~events
                      ~on_send_result:(fun result ->
                        settle_delivery
                          (Result.map_error
                             (fun error ->
                                Format.asprintf "%a" Keeper_chat_discord.pp_error error)
                             result))
                      ())
                | None ->
                  settle_delivery (Error "DISCORD_BOT_TOKEN is not configured");
                  Keeper_chat_events.reader_gone events)
             | Keeper_continuation_channel.Slack
                 { channel_id; thread_ts; team_id; user_id; direct_messages_team_id; registration; _ } ->
               (match
                  Slack_apps.await_delivery_token ~clock ~keeper_name
                with
                | Ok token ->
                  let initial_session_title =
                    Keeper_chat_slack.initial_session_title_of_turn
                      ~direct_messages_team_id
                      ~thread_ts
                      ~external_message_id:operation_payload.Server_keeper_chat_operation_input.source.external_message_id
                      ~prompt:payload.Server_keeper_chat_request.message
                  in
                  (* An admitted operation may outlive its installation
                     or its writer's grant. Read both again inside each
                     attempt, including a retry after a Slack pause. *)
                  let permitted check () =
                    Slack_apps.permits_delivery ~keeper_name ~token (fun ~app_workspace ->
                      check (Runtime_account_access.keeper_access_environment ())
                        ~keeper:keeper_name ~app_workspace:(Some app_workspace)
                        operation_payload.Server_keeper_chat_operation_input.source.continuation_channel)
                  in
                  let release_reply =
                    let config = Mcp_server.workspace_config state in
                    Server_connector_path.release_answer
                      ~ground:(fun () -> Patchbay_walk_host.live_ground ~config)
                      ~config ~keeper_name ~chat_writer ~operation_id
                      ~message:payload.Server_keeper_chat_request.message
                      ~route:operation_payload.Server_keeper_chat_operation_input.source.continuation_channel
                      ~tell:(Server_slack_turn_reactions.tell turn_reactions ~keeper_name operation)
                  in
                  (* The original writer determines delivery rights. The patch
                     can independently hold a draft for either kind of writer. *)
                  let authorize =
                    match chat_writer with
                    | Slack_turn_admission_laws.Allowed _ ->
                      permitted Slack_sender_access.may_post_reply
                    | Guest -> permitted Slack_sender_access.may_post_guest_reply
                    | Not_slack | Zone_unreadable | Links_off | Refused | No_environment ->
                      (fun () -> false)
                  in
                  (* Only a private, directly delivered owner reply can
                     even need to wait for a Slack approval card. *)
                  let approval_registration =
                    match chat_writer, direct_messages_team_id, release_reply with
                    | Slack_turn_admission_laws.Allowed _, Some _, None -> registration
                    | Allowed _, _, _ | (Guest | Not_slack | Zone_unreadable | Links_off
                                       | Refused | No_environment), _, _ -> None
                  in
                  let interactive_tool_approval () =
                    Option.is_none release_reply && permitted Slack_sender_access.may_post_approval ()
                  in
                  fork_adapter (fun () ->
                    Keeper_chat_slack.adapter_loop
                      ~authorize ~release_reply
                      ~on_upload ~on_visible_reply:(observe_connector_reply
                        (External_activity_capture.post_channel `Slack ~channel_id
                           (Some operation_payload.Server_keeper_chat_operation_input.source.continuation_channel)))
                      ~clock
                      ~token
                      ~channel:channel_id
                      ?thread_ts
                      ?recipient:
                        (Keeper_chat_slack.stream_recipient ~direct_messages_team_id
                           ~team_id ~user_id)
                      ?initial_session_title
                      ?approval_registration
                      ~interactive_tool_approval
                      ?approval_ingress:(Server_slack_in_process_gateway.approval_ingress ())
                      ~keeper_name
                      ~mentionable:
                        (match release_reply with
                         | Some _ -> []
                         | None -> Keeper_surface_post.slack_mentionable
                           ~additional_user_ids:
                             (Keeper_external_attention.slack_attention_user_ids ~channel_id
                                (Keeper_external_attention.load_recent_events ~base_path ~keeper_name)
                              @ Keeper_surface_post.observed_slack_channel_users
                                  ~keeper_name ~channel_id)
                           ~channel_id ~thread_ts
                           ~asker:user_id
                           (Keeper_chat_store.load ~base_dir:base_path ~keeper_name))
                      ~extra_mentionable:(fun () ->
                        Keeper_surface_post.observed_slack_channel_users
                          ~keeper_name ~channel_id)
                      ~events
                      ~base_path
                      ~on_send_result:(fun result ->
                        settle_delivery
                          (Result.map_error
                             (fun error ->
                                Format.asprintf "%a" Keeper_chat_slack_post.pp_error error)
                             result))
                      ())
                | Error token_error ->
                  settle_delivery (Error (Slack_app.token_error_to_string token_error));
                  Keeper_chat_events.reader_gone events)
             (* The asker is another Keeper, so the answer goes onto its own
                event queue rather than to a screen. Unlike the connector
                adapters there is nothing to stream: [Reply_details] carries
                the finalized visible reply in one event, so this loop only
                remembers it and commits once the run ends. A failed commit
                settles as a delivery failure, which is what marks the
                operation [Delivery_failed] instead of acknowledging an answer
                the asker never got. *)
             (* Messages.app cannot edit a message once it is sent, so there
                is no partial delivery to project and nothing for a streaming
                adapter to do: the reply goes out once, whole, when the run
                ends. That is the Keeper arm's shape rather than the Discord
                and Slack ones, which is why iMessage has no
                [Keeper_chat_*] adapter module beside theirs. *)
             | (Keeper_continuation_channel.Telegram
                  {bot_user_id;chat_id;message_thread_id;direct_messages_topic_id;reply_to_message_id;_} as destination) ->
               let observe = observe_reply Telegram ~answer:None in
               fork_adapter (fun () ->
                 let load_blocks turn_ref =
                   let select (row:Keeper_chat_store.chat_message) =
                     row.role = Keeper_chat_store.Role.Assistant
                     && Option.fold ~none:false ~some:(Ids.Turn_ref.equal turn_ref) row.turn_ref in
                   Keeper_chat_store.load_captured_result ~select
                     ~base_dir:(Mcp_server.workspace_config state).base_path ~keeper_name
                   |> Result.map_error Keeper_chat_store.strict_decode_error_to_string
                   |> fun result -> Result.bind result (fun rows ->
                     match List.map Keeper_chat_store.captured_row_message rows with
                     | [row] when Option.fold ~none:false
                         ~some:(Keeper_telegram_coordinates.matches_surface ~bot_user_id ~chat_id
                           ~message_thread_id ~direct_messages_topic_id ~reply_to_message_id) row.surface
                         && row.conversation_id = operation_payload.Server_keeper_chat_operation_input.source.conversation_id -> Ok row.blocks
                     | [_] -> Error "Telegram terminal assistant destination differs from operation"
                     | [] -> Error "Telegram terminal assistant row is not persisted"
                     | _::_ -> Error "Telegram terminal assistant row is ambiguous") in
                 let check_resume () =
                   Result.bind (Keeper_native_origin_reply.of_continuation destination)
                     (Keeper_native_origin_reply.check_binding ~keeper_name)
                 in
                 settle_delivery (Keeper_chat_telegram.deliver ~events ~load_blocks ~send:(fun messages ->
                   let sent = Channel_gate_telegram_state.send_message ~clock ~bot_user_id ~chat_id ~check_resume
                     ~message_thread_id ~direct_messages_topic_id ~reply_to_message_id ~html:true ~messages ()
                     |> Result.map_error (Format.asprintf "%a" Channel_gate_telegram_state.pp_send_error) in
                   observe sent;
                   sent)))
             | Keeper_continuation_channel.Imessage { chat_guid; _ } ->
               let observe = observe_reply Imessage ~answer:None in
               (match Channel_gate_imessage_state.reply_target ~chat_guid with
                | Error detail ->
                  settle_delivery (Error detail);
                  Keeper_chat_events.reader_gone events
                | Ok target_chat_guid ->
                  fork_adapter (fun () ->
                    let rec loop reply =
                      match Keeper_chat_run_signal.read events with
                      | Keeper_chat_run_signal.Closed ->
                        settle_delivery (Error no_terminal_before_close)
                      | Keeper_chat_run_signal.Reply details ->
                        loop (Keeper_chat_run_signal.visible_text details)
                      | Keeper_chat_run_signal.Finished ->
                        settle_delivery
                          (match reply with
                           (* A run that produced no visible reply has been
                              delivered in full; sending an empty iMessage
                              would be worse than sending none. *)
                           | None -> Ok ()
                           | Some reply ->
                             let sent = Channel_gate_imessage_state.send_message
                               ~chat_guid:target_chat_guid ~content:reply ()
                               |> Result.map_error Imessage_applescript.error_to_string in
                             observe sent;
                             sent)
                      | Keeper_chat_run_signal.Failed { message; _ } ->
                        settle_delivery (Error message)
                      | Keeper_chat_run_signal.Progress -> loop reply
                    in
                    loop None))
             | Keeper_continuation_channel.Keeper { keeper_name = asked_by } ->
               fork_adapter (fun () ->
                 (* The answer goes into the asker's queue on this disk. A stop
                    waits for that write, so the asker's queue and this
                    operation's record agree on whether it was answered. *)
                 let commit terminal =
                   Server_keeper_chat_handover.commit handover (fun () ->
                     List.fold_left (fun prior member_id ->
                       let delivered = Keeper_delegate_completion_wake.deliver
                         ~base_path:(Mcp_server.workspace_config state).base_path ~asked_by
                         ~operation_id:(Keeper_chat_operation.Operation_id.to_string member_id)
                         ~delegate:keeper_name ~terminal () in
                       match prior, delivered with
                       | Error _, _ -> prior
                       | Ok (), result -> result) (Ok ()) member_ids)
                 in
                 let handed_over (details : Keeper_chat_events.reply_details) =
                   Keeper_turn_outcome.equal details.turn_outcome
                     Keeper_turn_outcome.Handed_to_next_turn
                 in
                 let rec loop reply =
                   match Keeper_chat_run_signal.read events with
                   | Keeper_chat_run_signal.Closed ->
                     settle_delivery (Error no_terminal_before_close)
                   | Keeper_chat_run_signal.Reply details -> loop (Some details)
                   | Keeper_chat_run_signal.Finished ->
                     (match reply, pending_continuation () with
                      | Some details, _ when handed_over details ->
                        (* The next turn answers people. The Keeper that asked
                           gets nothing more on this request, so it is told
                           now. *)
                        commit (Keeper_event_queue.Delegate_failed delegate_goes_on_alone)
                      | (Some _ | None), Ok (Some _) -> settle_delivery (Ok ())
                      | (Some _ | None), Error detail -> settle_delivery (Error detail)
                      | (Some _ | None), Ok None -> commit
                          (match Option.bind reply Keeper_chat_run_signal.visible_text with
                           | Some reply -> Keeper_event_queue.Delegate_replied reply
                           | None -> Keeper_event_queue.Delegate_no_reply))
                   | Keeper_chat_run_signal.Failed { message; _ } ->
                     settle_delivery (Error message)
                   | Keeper_chat_run_signal.Progress -> loop reply
                 in
                 loop None)
             | Keeper_continuation_channel.Unrouted { reason } ->
               settle_delivery (Error ("unrouted Keeper chat operation: " ^ reason));
               Keeper_chat_events.reader_gone events);
            let agent_name =
              if Server_keeper_chat_request.has_external_speaker payload
              then
                Gate_keeper_backend.agent_name_for_channel_actor
                  ~channel:payload.Server_keeper_chat_request.channel
                  ~channel_workspace_id:payload.Server_keeper_chat_request.channel_workspace_id
                  ~channel_user_id:payload.Server_keeper_chat_request.channel_user_id
              else operation_payload.Server_keeper_chat_operation_input.source.submitted_by
            in
            let run_turn () =
              (* Before the turn, so these calls stand ahead of its own. *)
              keep_calls_of_cut_runs ~keeper_name batch_members
                ~keep:(fun ~operation_id ~surface ~conversation_id ->
                  Server_keeper_operation_transcript.keep_calls_of_cut_runs ~base_dir:base_path
                    ~keeper_name ~operation_id ~run ~surface ?conversation_id ());
              Server_keeper_chat_turn.process_single_turn
                ~batch_binding:(Option.map (fun (member : Keeper_chat_operation.batch_membership) ->
                  operation.operation_id, member.execution_id) operation.batch_membership)
                ~user_row_origin:(match batch_members with
                  | [] | [_] -> operation_payload.Server_keeper_chat_operation_input.source.user_row_origin
                  | _ -> Keeper_chat_store.Already_persisted_upstream)
                ~submission:
                  { operation_id = operation.operation_id
                  ; run
                  ; admission_token
                  ; surface = operation_payload.source.surface
                  ; speaker =
                      Server_keeper_chat_request.chat_speaker_of_request
                        ~chat_writer:operation_payload.chat_writer
                        payload
                  ; conversation_id = operation_payload.source.conversation_id
                  ; external_message_id = operation_payload.source.external_message_id
                  ; workspace_id = operation_payload.source.workspace_id
                  ; extra_mentions = operation_payload.source.extra_mentions
                  ; slack_bot_id = operation_payload.slack_bot_id
                  ; slack_secondary_content = operation_payload.slack_secondary_content
                  ; passive_quote = operation_payload.passive_quote
                  ; dashboard_sender =
                      Keeper_chat_operation_payload.dashboard_writer operation_payload.source
                  ; input_writers = operation_payload.input_writers
                  ; input_marker = operation_payload.input_marker
                  ; chat_writer = operation_payload.chat_writer
                  }
                ~state
                ~clock
                ~thread_id:operation_payload.Server_keeper_chat_operation_input.source.thread_id
                ~continuation_channel:operation_payload.Server_keeper_chat_operation_input.source.continuation_channel
                ~payload
                ~run_id:(Keeper_chat_operation_batch.run_id operation.operation_id)
                ~message_id:("keeper-operation-message-" ^ operation_id)
                ~agent_name
                ~events
            in
            (* The turn is the bus's only publisher; when it returns, by value
               or by exception, nothing can publish again, so the bus closes
               here and the adapter's read ends. A cancelled child cancels the
               adapter as well, so a cancelled close changes nothing. *)
            let outcome =
              match run_turn () with
              | outcome ->
                Keeper_chat_events.close events;
                outcome
              | exception exn ->
                let bt = Printexc.get_raw_backtrace () in
                (try Keeper_chat_events.close events with
                 | Eio.Cancel.Cancelled _ -> ());
                Printexc.raise_with_backtrace exn bt
            in
            let delivery = Server_keeper_chat_handover.await handover in
            let operation_state () =
              Keeper_owner_registry.operation_of_draining_child
                ~base_path:(Mcp_server.workspace_config state).base_path ~keeper_name
                operation.operation_id
              |> Result.map_error Keeper_owner_registry.command_error_to_string
              |> fun result -> Result.bind result (function Some operation -> Ok operation.Keeper_chat_operation.state
                | None -> Error "claimed operation disappeared before settlement") in
            operation_execution_of_outcome
              ~operation_state ~pending_continuation ~outcome ~delivery))))))))

  in
  match
    Keeper_turn_dispatch_authority.run execute_admitted
  with
  | execution -> execution
;;

let journal_replay_frames ~base_path ~keeper_name ~operation_id ~resume =
  from_journal ~base_path ~keeper_name ~operation_id
    ~reader:("replay since_seq=" ^ Server_keeper_chat_replay.resume_to_string resume)
    ~none:[]
    (fun entries ->
      let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
      List.map
        (fun (entry : Keeper_chat_event_log.journaled_event) ->
           { entry with event = Keeper_chat_events.mask_approval_values redaction entry.event })
        entries
      |> Server_keeper_chat_replay.replay ~base_path
           ~redact_text:(Keeper_secret_redaction.redact_text redaction) ~resume)
;;

(* The end of the run an operation is, built from its record
   (RFC-agui-1-0-conformance D2 「run 의 끝」): RUN_FINISHED for Succeeded and
   Cancelled, RUN_ERROR with the record's public failure for Failed, stamped
   with the completion time. The record holds no seq, so the frame has no
   position. [None] while the operation can still run, deferred or not. *)
let settled_run_end ~keeper_name (operation : Keeper_chat_operation.t) =
  let run_finished ~completed_at outcome =
    Ag_ui.run_finished ~timestamp:completed_at ~thread_id:(Ag_ui.keeper_thread_id keeper_name)
      ~run_id:(Keeper_chat_operation_batch.run_id operation.operation_id) ~outcome ()
  in
  match operation.state with
  | Queued | Running _ -> None
  | Succeeded { completed_at; _ } -> Some (completed_at, run_finished ~completed_at Run_succeeded)
  | Cancelled { completed_at } -> Some (completed_at, run_finished ~completed_at Run_cancelled)
  | Failed { completed_at; failure } ->
    Some
      ( completed_at
      , Ag_ui.run_error ~timestamp:completed_at
          ~message:(Keeper_chat_operation.public_failure_detail failure)
          ~code:(Keeper_chat_operation.failure_kind_to_string failure.kind) () )

let operation_run_end ~keeper_name operation =
  Option.map snd (settled_run_end ~keeper_name operation)

(* The frames that end an operation's run (RFC-agui-1-0-conformance D2
   「끊긴 item」): the ends of the items its journal left open, then the run's
   end from the record, both stamped with the completion time. A turn whose
   process stopped wrote no end; the restart puts the operation back in the
   queue, and a cancel can settle it there with that turn's items open. [None]
   while the operation can still run. *)
type run_close = { item_ends : Ag_ui.event list; run_end : Ag_ui.event }

let operation_run_close ~base_path ~keeper_name (operation : Keeper_chat_operation.t) =
  Option.map
    (fun (completed_at, run_end) ->
      let item_ends =
        from_journal ~base_path ~keeper_name
          ~operation_id:(Keeper_chat_operation.Operation_id.to_string operation.operation_id)
          ~reader:"run end item close" ~none:[]
          (fun entries ->
            let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
            Server_keeper_chat_replay.open_item_ends ~base_path
              ~redact_text:(Keeper_secret_redaction.redact_text redaction)
              ~timestamp:completed_at entries)
      in
      { item_ends; run_end })
    (settled_run_end ~keeper_name operation)

(* What the settlement adds to the wire of one operation, in order. A failure
   it wrote to the journal goes as the frames replay projects at that seq:
   the ends of the items the turn left open and masc.KEEPER_TURN_FAILED. Then
   the run's end from the record, whatever the journal and the failure
   projection did: the record is committed before this hook runs. *)
let publish_settled_operation ~base_path ~keeper_name ~turn_failure_seq
    (operation : Keeper_chat_operation.t) =
  let operation_id = Keeper_chat_operation.Operation_id.to_string operation.operation_id in
  let publish position event =
    Keeper_chat_broadcast.operation_event ~keeper_name ~operation_id ~position ~event;
    Server_keeper_chat_live_sinks.publish_operation_live_event ~base_path ~keeper_name ~operation_id ~position event
  in
  Option.iter (fun seq ->
    journal_replay_frames ~base_path ~keeper_name ~operation_id
      ~resume:(Server_keeper_chat_replay.From_seq seq)
    |> List.iter (fun ((position : Chat_frame_position.t), event) ->
      if Int.equal position.seq seq then publish (Some position) event))
    turn_failure_seq;
  Option.iter
    (fun { item_ends; run_end } ->
      let close = item_ends @ [ run_end ] in
      (* Every live sink takes the whole close before any observer does. A
         live push suspends nowhere (a Stdlib mutex, then a pump push within
         its reserved capacity), so no heartbeat end, which carries the same
         item ends, comes between an item's end and the run's end. Observer
         fan-out runs external callbacks and goes after. *)
      List.iter
        (Server_keeper_chat_live_sinks.publish_operation_live_event ~base_path ~keeper_name ~operation_id ~position:None)
        close;
      List.iter
        (fun event ->
          Keeper_chat_broadcast.operation_event ~keeper_name ~operation_id ~position:None ~event)
        close)
    (operation_run_close ~base_path ~keeper_name operation)

(* The decision of a handed-over request becomes a turn's only when the request
   has ended ([Keeper_heartbeat_stimulus_intake.row_owner]). The wake that came
   with the decision is spent by then, so without this one the Keeper finds the
   decision when something else wakes it. The decision itself is on its queue
   row: a Keeper that cannot be woken now takes it from there later. *)
let wake_for_handed_over_decision ~base_path ~keeper_name =
  match
    Keeper_registry.wakeup_running ~intent:Keeper_registry.Hitl_resolution ~base_path keeper_name
  with
  | Keeper_registry.Signaled -> ()
  | Keeper_registry.Deferred_unregistered | Keeper_registry.Deferred_not_running _
  | Keeper_registry.Deferred_lifecycle _ ->
    Log.Keeper.info ~keeper_name
      "the decision of a handed-over request waits until the Keeper runs again"
;;

(* The Owner supplies the committed batch. Looking it up through admission
   here would fail during shutdown and re-enter the actor while it is settling.
   Projection errors leave the immutable failure available for restart; the
   run's end still goes out, since the record already holds it. *)
let on_operation_execution_settled ~base_path ~keeper_name ~claimed_operation_id
    ~operations ~execution =
  match claimed_operation_id with
  | None -> ()
  | Some _ ->
    (* Logging is secondary to projecting the already committed outcome.
       The same failure explains every operation in this batch. *)
    let failure_detail =
      match execution with
      | Keeper_operation_runner.Operation_succeeded _ | Keeper_operation_runner.Operation_handed_over _
      | Keeper_operation_runner.Operation_deferred -> None
      | Keeper_operation_runner.Operation_failed { detail; _ } ->
        let masked () =
          let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
          Keeper_secret_redaction.redact_text redaction detail
        in
        match masked () with
        | safe -> Some safe
        | exception exn ->
          Llm_provider.Reserved_exn.reraise_if_reserved exn;
          Some "detail withheld because masking failed"
    in
    List.iter (fun (operation : Keeper_chat_operation.t) ->
      let operation_id =
        Keeper_chat_operation.Operation_id.to_string operation.operation_id
      in
      Option.iter (fun detail ->
        Log.Keeper.warn ~keeper_name "keeper_chat_error incident_id=%s detail=%s"
          operation_id detail) failure_detail;
      let log_pending error =
        Log.Keeper.error ~keeper_name
          "chat operation projection pending operation=%s: %s"
          operation_id
          (Keeper_chat_failure_projection.error_to_string error) in
      let turn_failure_seq =
        match Keeper_chat_failure_projection.persist ~base_path ~keeper_name operation with
        | Error error -> log_pending error; None
        | Ok Not_failed -> None
        | Ok (Projected { transcript; journal }) ->
          (match transcript with Ok () -> () | Error error -> log_pending error);
          (match journal with
           | Ok (Keeper_chat_event_log.Recorded_terminal_error { seq; _ }) -> Some seq
           (* The turn published this failure at its seq already. *)
           | Ok (Keeper_chat_event_log.Existing_terminal_error _) -> None
           | Error error -> log_pending error; None)
      in
      publish_settled_operation ~base_path ~keeper_name ~turn_failure_seq operation)
      operations;
    match execution with
    | Keeper_operation_runner.Operation_handed_over _ ->
      wake_for_handed_over_decision ~base_path ~keeper_name
    (* A run that failed can leave its decision too. Waking for it would start
       the next turn on the provider that has just failed. *)
    | Keeper_operation_runner.Operation_succeeded _ | Keeper_operation_runner.Operation_deferred
    | Keeper_operation_runner.Operation_failed _ -> ()
;;

(* A queue cancel runs no turn, so it journals nothing and has no failure to
   project. A queued operation is fresh, a continuation whose last turn wrote
   its end (Run_finished or Event_error) before it went back, or one a
   restart put back, whose cut turn wrote no end. Each cancelled member's
   response and observers get the ends of the items its journal left open,
   then RUN_FINISHED with outcome cancelled (operation_run_close). *)
let on_queued_operation_cancelled ~base_path ~keeper_name ~operations =
  keep_calls_of_cut_runs ~keeper_name operations
    ~keep:(fun ~operation_id ~surface ~conversation_id ->
      Server_keeper_operation_transcript.keep_calls_of_cancelled_request ~base_dir:base_path
        ~keeper_name ~operation_id ~surface ?conversation_id ());
  List.iter
    (publish_settled_operation ~base_path ~keeper_name ~turn_failure_seq:None)
    operations
;;

let operation_runner ~state ~clock ~turn_reactions : Keeper_operation_runner.operation_runner =
  let base_path = (Mcp_server.workspace_config state).base_path in
  { ready =
      (fun ~keeper_name ->
         match Keeper_registry.get_with_health ~base_path keeper_name with
         | Some (_, Keeper_registry.Healthy) -> true
         | None | Some (_, Keeper_registry_types.Lifecycle_transaction_reserved _)
         | Some (_, Keeper_registry_types.Meta_validation_failed _)
         | Some (_, Keeper_registry_types.Required_field_missing _)
         | Some (_, Keeper_registry_types.Base_path_mismatch _)
         | Some (_, Keeper_registry_types.Name_mismatch _) -> false)
  ; execute = operation_executor ~state ~clock ~turn_reactions
  ; on_execution_settled =
      (fun ~keeper_name ~claimed_operation_id ~operations ~execution ->
         on_operation_execution_settled ~base_path ~keeper_name ~claimed_operation_id
           ~operations ~execution;
         Server_slack_turn_reactions.project ?settled:claimed_operation_id
           turn_reactions ~keeper_name operations)
  ; on_queued_operation_cancelled =
      (fun ~keeper_name ~operations ->
         on_queued_operation_cancelled ~base_path ~keeper_name ~operations;
         Server_slack_turn_reactions.project turn_reactions ~keeper_name operations)
  ; on_interrupted_by_restart =
      (fun ~keeper_name ~operations ->
         Server_slack_turn_reactions.project turn_reactions ~keeper_name operations)
  }
;;
