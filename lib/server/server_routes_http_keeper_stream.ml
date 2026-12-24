open Server_auth

(* SSE reconnect backoff (ms) primed on the dashboard keeper-chat streams. Shared
   with {!Server_routes_http_routes_dashboard} (via [open]) so the two dashboard
   priming sites cannot silently diverge. Intentionally distinct from
   {!Server_mcp_transport_http_headers.sse_retry_ms} (3000, the MCP transport). *)
let sse_dashboard_retry_backoff_ms = 1500

let keeper_chat_stream_request_headers request =
  Httpun.Headers.of_list
    (Server_sse_headers.stream Revalidate
    @ admitted_cors_headers request)



(* Reconnect dedup: a live or buffered frame is dropped only
   when the replay already wrote that exact position. A "highest position
   written" mark would also drop a frame whose event's journal append failed
   (stage-1 fail-open): with seq 4 absent from the journal and 5 replayed, a
   mark of 5 loses 4, which only the live sink still holds. Membership loses
   nothing; such a frame may then arrive after a higher replayed position,
   which is the price of the fail-open journal, not of the reconnect. Frames
   without a position never went through the bus and always pass. *)
let live_event_is_new ~replayed = function
  | None -> true
  | Some position -> not (Hashtbl.mem replayed position)
;;

(* A heartbeat reads the operation record. A running or queued operation gets
   a comment; a settled one, the run's end the record builds. *)
let operation_heartbeat_decision ~run_close = function
  | None -> `Retain_idle_timeout
  | Some operation ->
    (match run_close operation with
     | None -> `Send_comment
     | Some close -> `Send_run_end close)
;;

(* Everything a reconnect replays, or nothing. Reads the journal, projects it
   with the keeper's current redaction snapshot, and keeps every failure
   inside this function — missing, unreadable, corrupt, or a journaled event
   the projection refuses (Ag_ui.run_error rejects an empty run_error
   message) — because the caller runs on the server-lifetime switch, where an
   escaped exception would take the server down. A missing journal is a
   queued operation with nothing journaled yet, so it is silent; the rest
   warn and the stream continues live-only, as before this feature. *)


let keeper_chat_max_queued_events = 4096

(* What the sending fiber takes from a Keeper chat stream's queue. The live
   sink puts [Live], the settle hook's run end among them. The sending fiber
   puts [Run_end] after the replay, so it comes after every live event that
   arrived during it; the heartbeat puts it when the record settled. The
   first end sent closes the stream, so a response carries one. *)
type chat_stream_item =
  | Live of Chat_frame_position.t option * Ag_ui.event
  | Run_end of Server_keeper_chat_operation_runner.run_close  (** The end the operation record and journal build. *)

let keeper_chat_step ~replayed : chat_stream_item -> Server_sse_pump.step = function
  | Live (position, event) ->
    if not (live_event_is_new ~replayed position)
    then Skip
    else
      let frame = Ag_ui.chat_event_to_sse ?position event in
      if Server_keeper_chat_live_sinks.ag_ui_terminal_event event then Send_last frame else Send frame
  | Run_end { item_ends; run_end } ->
    (* One write, so no other frame comes between an item's end and the
       run's end. *)
    Send_last (String.concat "" (List.map Ag_ui.chat_event_to_sse (item_ends @ [ run_end ])))
;;

(* The operation for the heartbeat, or [None] after a warning when the record
   cannot be read. *)
let read_operation ~base_path ~keeper_name ~operation_id request_id =
  match Keeper_owner_registry.exact_operation ~base_path ~keeper_name request_id with
  | Ok (Some operation) -> Some operation
  | Ok None -> None
  | Error error ->
    Log.Keeper.warn
      "keeper chat heartbeat could not read operation=%s: %s"
      operation_id
      (Keeper_owner_registry.command_error_to_string error);
    None
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    Log.Keeper.warn
      "keeper chat heartbeat operation read raised operation=%s: %s"
      operation_id
      (Printexc.to_string exn);
    None
;;

(* The response asks this once its stream was quiet for an interval. An
   operation the registry does not hold, as before its submit is accepted,
   reads as no record and gets [Quiet]. *)
let keeper_chat_idle ~operation ~run_close ~queue_run_end : Server_sse_response.idle =
  match operation_heartbeat_decision ~run_close (operation ()) with
  | `Send_comment ->
    (* A queued operation has no journal events until its Keeper gets the
       slot. The comment keeps the stream alive during that silence, so a
       healthy queue does not trip the TUI's per-chunk idle bound. It proves
       only transport liveness, not model progress. *)
    Keepalive
  | `Send_run_end run_end ->
    (* The record settled and this quiet stream did not carry the end: the
       settle hook ran before the client attached, or its frame is still
       behind. The end goes through the queue, behind the frames already in
       it, and the sending fiber closes the stream after it. *)
    queue_run_end run_end;
    Quiet
  | `Retain_idle_timeout ->
    (* The operation record cannot be read. A comment would hold the stream
       open with nothing able to end it if the operation settled without a
       wire terminal, so nothing is written and the TUI's idle bound stays
       in force. Cost: with no write, a departed client goes unnoticed
       until the record is readable again. *)
    Quiet
;;

(* What a Keeper chat stream writes after an accepted submit, in order: the
   head, the reconnect replay, then the live events through the pump.
   [run_end] is asked after the replay: the end the record held when the
   submit was accepted, which goes behind the live events queued meanwhile.
   [None] when the client was gone before the live part. *)
let serve_accepted_chat ~send ~closed ~queue ~head_frame ~replay ~run_end =
  match (send head_frame : Server_sse_response.outcome) with
  | Closed | Stalled -> None
  | Written ->
    (* Positions the replay wrote to this stream. Only this fiber reads and
       writes it. *)
    let replayed : (Chat_frame_position.t, unit) Hashtbl.t = Hashtbl.create 64 in
    let rec send_replay = function
      | [] -> true
      | (position, event) :: rest ->
        Hashtbl.replace replayed position ();
        (match (send (Ag_ui.chat_event_to_sse ~position event) : Server_sse_response.outcome) with
         | Written -> send_replay rest
         | Closed | Stalled -> false)
    in
    if not (send_replay (replay ()))
    then None
    else (
      Option.iter (fun close -> Server_sse_pump.Queue.push queue (Run_end close)) (run_end ());
      Some
        (Server_sse_pump.run ~source:(Server_sse_pump.Queue.source queue)
           ~step:(keeper_chat_step ~replayed) ~closed ~send))
;;

(* The acceptance state RUN_STARTED reports for an operation record. *)
let operation_run_state : Keeper_chat_operation.state -> Keeper_chat_wire.Keeper_chat_wire_t.operation_state
  = function
  | Keeper_owner.Chat_operation.Queued -> Queued
  | Running _ -> Running
  | Succeeded _ -> Succeeded
  | Failed _ -> Failed
  | Cancelled _ -> Cancelled
;;

(* The Owner of a Keeper that only an operator starts still takes a message
   and holds it queued, and no turn runs to say why: the sender saw neither a
   reply nor a reason, and the message ran whenever the Keeper was next
   started. A new message for such a Keeper is refused here and writes
   nothing. An operation the store already holds is served as before, so a
   client that sends its id again reads that operation back. *)
let admit_to_unstarted_keeper ~state ~base_path ~keeper_name operation_id =
  if not (Keeper_runtime.awaits_operator_start (Mcp_server.workspace_config state) keeper_name)
  then Ok ()
  else (
    match Keeper_owner_registry.exact_operation ~base_path ~keeper_name operation_id with
    | Ok (Some (_ : Keeper_chat_operation.t)) -> Ok ()
    | Ok None -> Error `Not_started
    | Error error -> Error (`Owner error))
;;

(* The person a stored operation was admitted with, as the encoder that wrote
   its source chose: the same choice rebuilds the same source, so the store
   reads the operation back by its digest. *)
let person_of_stored_source (source : Keeper_chat_operation_payload.decoded_source) =
  match source.person_caller with
  | Some caller -> Server_keeper_chat_operation_input.Person_keeper_caller caller
  | None ->
    (match source.dashboard_sender with
     | Some writer -> Server_keeper_chat_operation_input.Writer writer
     | None -> Server_keeper_chat_operation_input.No_person)
;;

(* A message the store already holds is served as before, as
   [admit_to_unstarted_keeper] does: a client that sends its id again reads
   that operation back with the person it was admitted with, even if the
   owner's access changed since. Only a new message is refused. *)
let admit_dashboard_person ~base_path ~keeper_name ~principal ~pat_binding sender operation_id =
  match Server_keeper_chat_operation_input.dashboard_person ~keeper_name ~principal ~pat_binding sender with
  | Ok person -> Ok person
  | Error refusal ->
    (match Keeper_owner_registry.exact_operation ~base_path ~keeper_name operation_id with
     | Ok None -> Error (`Caller refusal)
     | Error error -> Error (`Owner error)
     | Ok (Some (operation : Keeper_chat_operation.t)) ->
       Keeper_chat_operation_payload.source_of_json operation.source
       |> Result.map person_of_stored_source
       |> Result.map_error (fun detail -> `Input detail))
;;

(* What the person a dashboard message names hears when the route does not
   admit them as a person Keeper's caller. The route's gate lets only the
   Keeper's owner through, so the refusal is about the owner's own Keeper:
   it has no Runtime, their access does not allow the turn now, or the
   access record could not be read. Nothing was queued for this attempt. *)
let denied_kind : Authz_decision.deny_reason -> Server_keeper_chat_public_error.kind = function
  | Authz_decision.Authorization_uncertain -> Access_unreadable
  | Authz_decision.Principal_inactive _
  | Authz_decision.Auth_binding_inactive
  | Authz_decision.Membership_inactive _
  | Authz_decision.Pat_expired
  | Authz_decision.Pat_scope_not_explicit
  | Authz_decision.Invocation_not_allowed
  | Authz_decision.Initiator_grant_not_current _
  | Authz_decision.Executor_grant_not_current _
  | Authz_decision.Runtime_unavailable _
  | Authz_decision.Provider_account_unavailable _
  | Authz_decision.Runtime_out_of_scope _
  | Authz_decision.Channel_out_of_scope _
  | Authz_decision.Effects_out_of_scope _
  | Authz_decision.Revocation_pending _
  | Authz_decision.Dependencies_not_cleared -> Turn_not_allowed
;;

let caller_refusal_kind : Runtime_account_access.refusal -> Server_keeper_chat_public_error.kind =
  function
  | Runtime_account_access.Turn_refused (Authz_keeper_turn.No_authorized_runtime _) ->
    Keeper_no_runtime
  | Runtime_account_access.Turn_refused (Authz_keeper_turn.Denied reason) -> denied_kind reason
  | Runtime_account_access.Not_published
  | Runtime_account_access.Zone_uncertain _
  | Runtime_account_access.Turn_refused Authz_keeper_turn.Not_bootstrapped ->
    Access_unreadable
  | Runtime_account_access.Turn_refused (Authz_keeper_turn.Keeper_not_made _)
  | Runtime_account_access.No_operator
  | Runtime_account_access.No_operator_keeper _
  | Runtime_account_access.Operator_cannot_use_person_home
  | Runtime_account_access.Operator_cannot_use_person_runtime _
  | Runtime_account_access.Not_the_assigned_runtime _
  | Runtime_account_access.Runtime_lent
  | Runtime_account_access.Not_active _
  | Runtime_account_access.No_membership _
  | Runtime_account_access.Home_unresolved _
  | Runtime_account_access.Not_a_declared_home
  | Runtime_account_access.Not_the_account_home _
  | Runtime_account_access.Not_the_account_integration _
  | Runtime_account_access.Not_the_account_key _
  | Runtime_account_access.Account_key_unusable _
  | Runtime_account_access.Home_asks_for_environment _
  | Runtime_account_access.Account_unavailable _
  | Runtime_account_access.Account_unread _
  | Runtime_account_access.Host_account _ ->
    Turn_not_allowed
;;

(* The RUN_ERROR a refused submit answers with: the public failure, with the
   detail in the server log under the same incident id. *)
let submit_refusal_frame ~keeper_name ~operation_id refusal =
  let public =
    match refusal with
    | `Input detail ->
      let public =
        Server_keeper_chat_public_error.make ~incident_id:operation_id Invalid_input
      in
      Log.Keeper.warn "keeper_chat_submit incident_id=%s code=%s detail=%s"
        public.incident_id public.code detail;
      public
    | `Owner error ->
      let public =
        Server_keeper_chat_public_error.make ~incident_id:operation_id
          (Keeper_chat_public_error.of_command_error error)
      in
      Log.Keeper.warn "keeper_chat_submit incident_id=%s code=%s detail=%s"
        public.incident_id public.code
        (Keeper_owner_registry.command_error_to_string error);
      public
    | `Caller refusal ->
      let public =
        Server_keeper_chat_public_error.make ~incident_id:operation_id
          (caller_refusal_kind refusal)
      in
      Log.Keeper.warn "keeper_chat_submit incident_id=%s code=%s detail=%s"
        public.incident_id public.code
        (Runtime_account_access.refusal_to_string refusal);
      public
    | `Not_started ->
      let public =
        Server_keeper_chat_public_error.make ~incident_id:operation_id Keeper_not_started
      in
      Log.Keeper.info "keeper_chat_submit incident_id=%s code=%s keeper=%s"
        public.incident_id public.code keeper_name;
      public
  in
  Ag_ui.chat_event_to_sse
    (Ag_ui.run_error ~message:public.Server_keeper_chat_public_error.message ~code:public.code ())
;;

(* The retry frame goes first: it sets the client's reconnect delay, and the
   client hears from the stream before the submit returns. The submit runs
   while that frame waits for the socket: a closed stream cannot roll back a
   durable acceptance, and a client that left before the head went out
   leaves the frame waiting until the stall bound (Server_sse_response
   [Stalled]). The next frame is sent after both. *)
let send_retry_beside_submit ~send ~retry_frame submit =
  Eio.Fiber.pair (fun () -> send retry_frame) submit
;;

let handle_keeper_chat_stream ~sw ~clock ~principal ~pat_binding state request reqd payload =
  let operation_id =
    Keeper_owner.Chat_operation.Operation_id.to_string payload.Server_keeper_chat_request.request_id
  in
  (* The heartbeat puts the record's end here too, so the queue comes before
     the response. *)
  let queue =
    Server_sse_pump.Queue.create ~max_queued_events:keeper_chat_max_queued_events
  in
  let response =
    Server_sse_response.respond
      ~sw
      ~clock
      ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
      ~idle:(fun () ->
        let base_path = (Mcp_server.workspace_config state).base_path in
        keeper_chat_idle
          ~operation:(fun () ->
            read_operation ~base_path ~keeper_name:payload.Server_keeper_chat_request.name ~operation_id payload.Server_keeper_chat_request.request_id)
          ~run_close:(Server_keeper_chat_operation_runner.operation_run_close ~base_path ~keeper_name:payload.Server_keeper_chat_request.name)
          ~queue_run_end:(fun close -> Server_sse_pump.Queue.push queue (Run_end close)))
      reqd
      (Httpun.Response.create ~headers:(keeper_chat_stream_request_headers request) `OK)
  in
  let thread_id = Ag_ui.keeper_thread_id payload.Server_keeper_chat_request.name in
  let send frame = Server_sse_response.send response frame in
  (* [sw] lives as long as the server, so a failure of this one stream is
     logged here instead of failing it. *)
  Eio.Fiber.fork ~sw (fun () ->
    match
    Eio.Switch.run (fun stream_sw ->
      Eio.Switch.on_release stream_sw (fun () -> Server_sse_response.close response);
      let base_path = (Mcp_server.workspace_config state).base_path in
      let interrupt_redaction =
        Keeper_secret_redaction.snapshot ~base_path ~keeper_name:payload.Server_keeper_chat_request.name
      in
      (* The sink is registered before the submit, so every event published
         for this operation from here on reaches this stream; what came before
         reaches it through the replay. Nothing between registering and
         putting the removal on the switch can be cancelled. A publisher still
         holding the removed sink only fills a queue nobody takes from. *)
      let unregister =
        Server_keeper_chat_live_sinks.register_operation_live_sink ~base_path ~keeper_name:payload.Server_keeper_chat_request.name ~operation_id
          (fun ~position event -> Server_sse_pump.Queue.push queue (Live (position, event)))
      in
      Eio.Switch.on_release stream_sw unregister;
      (* The response head: RUN_STARTED with how the submit was taken
         (RFC-agui-1-0-conformance D2 「응답 머리」). *)
      let head_frame (acceptance, interactive) =
        let operation = acceptance.Keeper_operation_inventory.operation in
        let state = operation_run_state operation.state in
        let interactive =
          Option.map (fun (receipt : Keeper_turn_slot.interactive_receipt) ->
            let public_interrupt_error detail =
              let public = Server_keeper_chat_public_error.make
                  ~incident_id:operation_id Interrupt_failed in
              Log.Keeper.warn ~keeper_name:payload.Server_keeper_chat_request.name
                "keeper_chat_interrupt incident_id=%s code=%s detail=%s"
                public.incident_id public.code
                (Keeper_secret_redaction.redact_text interrupt_redaction detail);
              ({ message = public.message
               ; code = public.code
               ; incident_id = public.incident_id
               } : Keeper_chat_wire.Keeper_chat_wire_t.interrupt_error)
            in
            let skipped (reason : Keeper_chat_wire.Keeper_chat_wire_t.interrupt_skipped) =
              false, None, Some reason
            in
            let signalled, interrupt_error, interrupt_skipped =
              match receipt.interrupt with
              | None -> false, None, None
              | Some Operation_interrupt_signalled -> true, None, None
              | Some (Operation_interrupt_failed detail) ->
                false, Some (public_interrupt_error detail), None
              | Some (Operation_not_current _) -> skipped Not_current
              | Some Operation_settling -> skipped Settling
              | Some Operation_maintenance_running -> skipped Maintenance_running
              | Some Operation_slot_held_by_autonomous_turn -> skipped Held_by_autonomous_turn
            in
            { Keeper_chat_wire.Keeper_chat_wire_t.outcome =
                (match receipt.outcome with
                 | Applied -> Applied
                 | Stale_control -> Stale_control
                 | Paused -> Paused
                 | Replayed -> Replayed)
            ; chat_control_token = receipt.chat_control_token
            ; signalled
            ; resumed = receipt.resumed
            ; interrupt_error
            ; interrupt_skipped
            }) interactive
        in
        Ag_ui.chat_event_to_sse
          (Ag_ui.run_started ~thread_id
             ~run_id:(Keeper_chat_operation_batch.run_id operation.operation_id)
             ~acceptance:
               { operation_id; state; queued_count = acceptance.queued_count; interactive }
             ())
      in
      (* Replay before live: the journal from [since_seq] on goes out
         through the same pure projection the live adapter uses, with the ts
         the bus stamped, so the bytes equal the frames the client missed. *)
      let replay_frames (acceptance : Keeper_operation_inventory.operation_acceptance) =
        match acceptance.existing, payload.Server_keeper_chat_request.since_seq with
        | true, resume ->
          Server_keeper_chat_operation_runner.journal_replay_frames ~base_path ~keeper_name:payload.Server_keeper_chat_request.name ~operation_id ~resume
        | false, Server_keeper_chat_replay.From_seq _ ->
          (* The owner has never seen this operation, so there is no turn
             to catch up on. Replaying here would read whatever a previous
             life of this operation_id left in the journal file. *)
          Log.Keeper.warn
            "keeper chat since_seq=%s ignored: operation=%s is a first submit"
            (Server_keeper_chat_replay.resume_to_string payload.Server_keeper_chat_request.since_seq)
            operation_id;
          []
        | false, Server_keeper_chat_replay.Whole_turn ->
          (* A first submit: nothing journaled, nothing asked for. *)
          []
      in
      (* The submit happens whether or not the client is still there, and the
         frames are built (and their failures logged) either way. *)
      let retry, submitted =
        send_retry_beside_submit ~send
          ~retry_frame:(Sse_wire.retry_frame ~milliseconds:sse_dashboard_retry_backoff_ms)
        @@ fun () ->
        let open Result.Syntax in
        let* person =
          admit_dashboard_person ~base_path ~keeper_name:payload.Server_keeper_chat_request.name ~principal ~pat_binding
            payload.Server_keeper_chat_request.sender payload.Server_keeper_chat_request.request_id
        in
        let* source =
          Server_keeper_chat_operation_input.operation_source_of_payload
            ~thread_id
            ~principal
            ~person
            ~user_row_origin:Keeper_chat_store.Needs_append
            payload
          |> Result.map_error (fun detail -> `Input detail)
        in
        let* () =
          admit_to_unstarted_keeper ~state ~base_path ~keeper_name:payload.Server_keeper_chat_request.name
            payload.Server_keeper_chat_request.request_id
        in
        (match payload.Server_keeper_chat_request.admission_intent with
         | Server_keeper_chat_request.Queue_only -> Keeper_owner_registry.submit_operation
             ~base_path ~keeper_name:payload.Server_keeper_chat_request.name ~operation_id:payload.Server_keeper_chat_request.request_id
             ~source ~input:(Server_keeper_chat_operation_input.operation_input_of_payload payload)
             |> Result.map (fun acceptance -> acceptance, None)
         | Server_keeper_chat_request.Interactive {control_token; target} -> Keeper_owner_registry.submit_interactive_operation
             ~base_path ~keeper_name:payload.Server_keeper_chat_request.name ~operation_id:payload.Server_keeper_chat_request.request_id
             ~source ~input:(Server_keeper_chat_operation_input.operation_input_of_payload payload) ~control_token ~target
             |> Result.map (fun (acceptance, receipt) -> acceptance, Some receipt))
        |> Result.map_error (fun error -> `Owner error)
      in
      let opening =
        match submitted with
        | Ok ((acceptance, _) as accepted) -> Ok (acceptance, head_frame accepted)
        | Error refusal ->
          Error (submit_refusal_frame ~keeper_name:payload.Server_keeper_chat_request.name ~operation_id refusal)
      in
      match retry, opening with
      | (Closed | Stalled), _ -> ()
      | Written, Error frame -> ignore (send frame : Server_sse_response.outcome)
      | Written, Ok (acceptance, frame) ->
        let operation = acceptance.operation in
        (match
           serve_accepted_chat ~send
             ~closed:(fun () -> Server_sse_response.await_closed response)
             ~queue ~head_frame:frame
             ~replay:(fun () -> replay_frames acceptance)
             ~run_end:(fun () ->
               Server_keeper_chat_operation_runner.operation_run_close ~base_path ~keeper_name:payload.Server_keeper_chat_request.name operation)
         with
         (* [Server_sse_response.send] logs a stalled frame with the request path. *)
         | None | Some (Client_gone | Stalled | Finished) -> ()
         | Some Source_stopped ->
           Log.Keeper.warn ~keeper_name:payload.Server_keeper_chat_request.name
             "keeper chat stream closed operation=%s: the client was %d events behind"
             operation_id keeper_chat_max_queued_events))
    with
    | () -> ()
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn ->
      Log.Keeper.warn ~keeper_name:payload.Server_keeper_chat_request.name
        "keeper chat stream failed operation=%s: %s" operation_id (Printexc.to_string exn))

(** Build routes for MCP server *)

module For_testing = struct
  let build_connector_turn ~base_path ~clock ~keeper_name ~operation_id ~received_at ~source ~input =
    let open Result.Syntax in
    let* input_marker =
      Server_keeper_chat_operation_input.input_marker_of_operation ~base_path operation_id
      |> Result.map_error (fun detail -> Server_keeper_chat_operation_input.Operation_source_unavailable detail)
    in
    let* _, chat_writer = Server_keeper_chat_operation_input.operation_chat_writer ~clock ~keeper_name source in
    Server_keeper_chat_operation_input.operation_payload_of_json
      ~connector_source:(base_path, clock)
      ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
      ~keeper_name
      ~operation_id
      ~input_marker
      ~chat_writer
      ~received_at
      ~source
      ~input
      ()
  ;;

  let connector_turn_payload ~base_path ~clock ~keeper_name ~operation_id ~received_at ~source ~input =
    build_connector_turn ~base_path ~clock ~keeper_name ~operation_id ~received_at ~source ~input
    |> Result.map (fun built -> built.Server_keeper_chat_operation_input.payload, built.Server_keeper_chat_operation_input.source.user_row_origin)
    |> Result.map_error Server_keeper_chat_operation_input.operation_payload_failure
  ;;

  let connector_turn_input ~base_path ~clock ~keeper_name ~operation_id ~received_at ~source ~input =
    build_connector_turn ~base_path ~clock ~keeper_name ~operation_id ~received_at ~source ~input
    |> Result.map (fun built ->
      ( Keeper_invocation_contract.direct_message_prompt built.Server_keeper_chat_operation_input.payload.Server_keeper_chat_request.direct_message
      , built.Server_keeper_chat_operation_input.passive_quote
      , built.Server_keeper_chat_operation_input.input_writers
      , built.Server_keeper_chat_operation_input.input_marker ))
    |> Result.map_error Server_keeper_chat_operation_input.operation_payload_error_to_string
  ;;

  let operation_execution_of_outcome = Server_keeper_chat_operation_runner.operation_execution_of_outcome
  let parse_request = Server_keeper_chat_request.parse_keeper_chat_stream_request
  let live_event_is_new = live_event_is_new
  let journal_replay_frames = Server_keeper_chat_operation_runner.journal_replay_frames
  let operation_run_end = Server_keeper_chat_operation_runner.operation_run_end
  type nonrec chat_stream_item = chat_stream_item =
    | Live of Chat_frame_position.t option * Ag_ui.event
    | Run_end of Server_keeper_chat_operation_runner.run_close
  let keeper_chat_step = keeper_chat_step
  let serve_accepted_chat = serve_accepted_chat
  let send_retry_beside_submit = send_retry_beside_submit
  let has_connector_context = Server_keeper_chat_request.has_connector_context
  let has_external_speaker = Server_keeper_chat_request.has_external_speaker
  let message_for_request = Server_keeper_chat_request.message_for_request
  let chat_surface_of_request = Server_keeper_chat_request.chat_surface_of_request
  let chat_speaker_of_request = Server_keeper_chat_request.chat_speaker_of_request
  let approval_gate_for_speaker = Server_keeper_chat_request.approval_gate_for_speaker
  let input_speaker_of_request = Server_keeper_chat_request.input_speaker_of_request
  let turn_instructions_for_request = Server_keeper_chat_request.turn_instructions_for_request
  let direct_message_of_request = Server_keeper_chat_request.direct_message_of_request
  let canonical_reply_payload_of_body = Server_keeper_chat_reply.canonical_reply_payload_of_body
  let projection_failure_issue = Server_keeper_chat_reply.projection_failure_issue
  let publish_turn_failure = Server_keeper_chat_turn.publish_turn_failure
  let direct_reply_terminal_error = Server_keeper_chat_reply.direct_reply_terminal_error
  let persisted_reply_blocks = Server_keeper_chat_reply.persisted_reply_blocks
  let queued_delivery_outcome_of_turn_ref =
    Server_keeper_chat_turn.queued_delivery_outcome_of_turn_ref
  let committed_delivery_outcome = Server_keeper_chat_turn.committed_delivery_outcome
  let empty_reply_delivery_plan = Server_keeper_chat_turn.empty_reply_delivery_plan
  let control_turn_delivery = Server_keeper_chat_turn.control_turn_delivery
  let surface_context_to_instructions = Server_keeper_chat_request.surface_context_to_instructions
  let keeper_tool_failure_log_details = Server_keeper_chat_reply.keeper_tool_failure_log_details
  type nonrec operation_wire_projection_mode = Server_keeper_chat_operation_runner.operation_wire_projection_mode =
    | Adapter_projects
    | Recorder_projects
    | No_observer_projection
  let operation_wire_projection_mode_of_channel =
    Server_keeper_chat_operation_runner.operation_wire_projection_mode_of_channel
  let create_operation_event_bus = Server_keeper_chat_operation_runner.create_operation_event_bus
  let on_operation_execution_settled = Server_keeper_chat_operation_runner.on_operation_execution_settled
  let on_queued_operation_cancelled = Server_keeper_chat_operation_runner.on_queued_operation_cancelled
  let publish_operation_live_event = Server_keeper_chat_live_sinks.publish_operation_live_event
  let publish_stream_events = Server_keeper_chat_turn.publish_stream_events
  let canonical_user_attachment_ids = Server_keeper_chat_turn.canonical_user_attachment_ids
  let tool_result_attachment_ids = Server_keeper_chat_turn.tool_result_attachment_ids
end
