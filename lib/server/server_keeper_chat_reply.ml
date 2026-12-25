(* Progressive-render hard-wrap width (characters) for streamed keeper replies —
   a UI readability chunk width, NOT an SSE/transport line-length limit. *)
let keeper_reply_chunk_hard_wrap_chars = 180

(* No cumulative timeout or work budget for keeper_msg. Keeper calls AGENT_CORE with
   unbounded turn/idle sentinels; turn, token, and cost usage are observations,
   not lifecycle authority. Explicit cancellation plus provider/tool progress
   boundaries settle real liveness failures without discarding the request or
   its terminal receipt. *)

(** Build a compact error-detail string for audit/telemetry, mirroring the
    MCP tool path.  Keeps long error bodies from dominating log/JSONL rows
    while preserving a diagnostic preview. *)
let keeper_tool_failure_error_detail ~duration_ms ~error_body =
  let error_preview_max = 200 in
  let truncated =
    String_util.utf8_safe ~max_bytes:(error_preview_max + 3) ~suffix:"..." error_body
    |> String_util.to_string
  in
  Printf.sprintf "duration_ms=%d|detail=%s" duration_ms truncated

(** Structured details for the dashboard [tool_call_failure] log event.
    Includes the typed [failure_class] and a bounded error preview. The full
    provider/tool body can be large or sensitive, so log rows carry size and
    truncation metadata instead of the raw body. *)
let keeper_tool_failure_log_details ~tool_name ~agent_name ~duration_ms
    ~streaming ~error_body ~failure_class =
  let preview =
    String_util.utf8_safe ~max_bytes:200 ~suffix:"..." error_body
  in
  `Assoc
    [
      ("event_family", `String "tool_call_failure");
      ( "failure_class",
        `String (Tool_result.tool_failure_class_to_string failure_class) );
      ("tool_name", `String tool_name);
      ("agent_name", `String agent_name);
      ("duration_ms", `Int duration_ms);
      ("streaming", `Bool streaming);
      ("error_body_preview", `String (String_util.to_string preview));
      ("error_body_truncated", `Bool (String_util.was_truncated preview));
      ("error_body_bytes", `Int (String.length error_body));
    ]

let split_keeper_reply_chunks (text : string) : string list =
  let len = String.length text in
  if len = 0 then
    []
  else
    let whitespace = function
      | ' ' | '\n' | '\t' -> true
      | _ -> false
    in
    let chunks = ref [] in
    let start = ref 0 in
    let last_space = ref None in
    let push stop =
      if stop > !start then
        chunks := String.sub text !start (stop - !start) :: !chunks;
      start := stop;
      last_space := None
    in
    for i = 0 to len - 1 do
      let ch = text.[i] in
      if ch = ' ' then last_space := Some i;
      let next_is_boundary =
        i + 1 >= len || whitespace text.[i + 1]
      in
      let hard_wrap =
        i - !start >= keeper_reply_chunk_hard_wrap_chars
        &&
        match !last_space with
        | Some idx -> idx > !start
        | None -> false
      in
      let should_break =
        (match ch with
         | '.' | '!' | '?' -> next_is_boundary
         | '\n' -> i + 1 < len && text.[i + 1] = '\n'
         | _ -> false)
        || hard_wrap
      in
      if should_break then
        match !last_space with
        | Some idx when hard_wrap -> push (idx + 1)
        | _ -> push (i + 1)
    done;
    if !start < len then
      chunks := String.sub text !start (len - !start) :: !chunks;
    (* Every chunk is kept, whitespace-only ones included: [push] never makes
       an empty one, and the joined chunks must equal [text]. Dropping the
       "\n" chunk between "첫 문단입니다." and "\n둘째" turned a paragraph
       break into a line break, and Discord and Slack post the joined deltas
       as the reply. *)
    List.rev !chunks

let dispatch
      ~sw
      ~clock
      ~on_event
      ~on_tool_stream_observation
      ~on_tool_result_ready
      ?approval_gate
      ~operation_id
      ~admission_token
      (state : Mcp_server.server_state)
      ~agent_name
      ~message
      ~input_speaker
      ~chat_writer
      ~input_writers
      ~input_marker
      ~continuation_channel
  : Keeper_turn.dispatch
  =
  let failed failure_class cause =
    Keeper_turn.Turn_failed
      { failure_class; failure = { Keeper_request_failure.cause }; turn_ref = None }
  in
  let context : _ Keeper_types_profile.context =
    { config = Mcp_server.workspace_config state
    ; agent_name
    ; sw
    ; clock
    ; proc_mgr = state.proc_mgr
    ; net = state.net
    ; publication_recovery_provider =
        Mcp_server.publication_recovery_availability_provider state
    }
  in
  match
    Keeper_turn.handle_keeper_msg_admitted
      ~operation_id
      ~admission_token
      ~input_speaker
      ~input_writers
      ~input_marker
      ~on_event
      ~on_tool_stream_observation
      ~on_tool_result_ready
      ?approval_gate
      ?event_bus:(Event_bus_slots.get_keeper ())
      ~continuation_channel
      ~chat_writer
      context
      message
  with
  | Turn_answered _ as answered ->
    (* The Keeper list shows what the turn changed. *)
    Keeper_tool_surface_ops.invalidate_keeper_list_cache ();
    answered
  | Turn_failed _ as failed -> failed
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception Workspace.Not_initialized ->
    failed Tool_result.Runtime_failure Keeper_request_failure.Server_not_initialized
  | exception exn when Keeper_registry_types.is_operator_interrupt exn ->
    (* #28810: an interrupt an operator asked for is a cancellation, not a
       crash. The guard covers every Eio delivery shape: bare, [Finally_raised]
       and [Multiple]. *)
    Log.Mcp.info "tools/call interrupted by operator (stream)";
    failed Tool_result.Operator_cancelled Keeper_request_failure.Operator_cancelled
  | exception exn ->
    let exn = Printexc.to_string exn in
    Log.Mcp.error "tools/call crashed (stream): %s" exn;
    failed
      Tool_result.Runtime_failure
      (Keeper_request_failure.Raised { site = Keeper_request_failure.Stream_dispatch; exn })
;;

(* What the audit log, the server log, telemetry and the tool registry keep of
   the call. *)
let record_call
      (state : Mcp_server.server_state)
      ~agent_name
      ~duration_ms
      (dispatch : Keeper_turn.dispatch)
  =
  let tool_name = "masc_keeper_msg" in
  let config = Mcp_server.workspace_config state in
  let disposition, failure =
    match dispatch with
    | Turn_answered { turn_outcome; _ } ->
      ( (if Keeper_turn_outcome.answer_comes_later turn_outcome
         then Tool_result.Deferred ()
         else Tool_result.Completed ())
      , None )
    | Turn_failed { failure_class; failure; turn_ref = _ } ->
      ( Tool_result.Failed failure_class
      , Some (failure_class, Keeper_request_failure.summary failure) )
  in
  let success = Option.is_none failure in
  let error_detail =
    Option.map
      (fun (_, error_body) -> keeper_tool_failure_error_detail ~duration_ms ~error_body)
      failure
  in
  Audit_log.log_tool_call config ~agent_id:agent_name ~tool_name ~success
    ~error_msg:error_detail ();
  Option.iter
    (fun (failure_class, error_body) ->
       (* The failure class owns its log level (#28878). *)
       Log.Keeper.emit
         (Tool_result.log_level_of_failure_class failure_class)
         ~details:
           (keeper_tool_failure_log_details ~tool_name ~agent_name ~duration_ms
              ~streaming:true ~error_body ~failure_class)
         "keeper tool call failed: masc_keeper_msg")
    failure;
  Option.iter
    (fun fs ->
       try
         Telemetry_eio.track_tool_called ~fs config ~tool_name ~agent_id:agent_name ~success
           ~duration_ms
           ~source:(Tool_registry.string_of_source Agent_internal)
           ?failure_class:(Option.map fst failure)
           ?error_kind:
             (if success then None else Telemetry_eio.error_kind_of_string "tool_failure")
           ?error_message:error_detail ()
       with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn -> Log.Misc.error "telemetry tracking failed: %s" (Printexc.to_string exn))
    state.fs;
  Tool_registry.record_call_if_known ~source:Agent_internal ~tool_name ~disposition ~duration_ms ()
;;

let execute_keeper_stream_tool_streaming
      ~sw
      ~clock
      ~on_event
      ~on_tool_stream_observation
      ~on_tool_result_ready
      ?approval_gate
      ~operation_id
      ~admission_token
      state
      ~agent_name
      ~message
      ~input_speaker
      ~chat_writer
      ~input_writers
      ~input_marker
      ~continuation_channel
  =
  let timer = Keeper_timing.start () in
  let dispatch =
    dispatch ~sw ~clock ~on_event ~on_tool_stream_observation ~on_tool_result_ready
      ?approval_gate ~operation_id ~admission_token state ~agent_name ~message ~input_speaker
      ~chat_writer ~input_writers ~input_marker ~continuation_channel
  in
  record_call state ~agent_name ~duration_ms:(Keeper_timing.elapsed_duration_ms timer) dispatch;
  dispatch
;;

type public_reply =
  { visible_reply : string
  ; turn_outcome : Keeper_turn_outcome.t
  ; turn_ref : Ids.Turn_ref.t
  ; delivered_to : Keeper_surface_post.delivery_target option
  }

let public_reply ~redact_text (answer : Keeper_turn.answer) =
  let visible_reply =
    match answer.turn_outcome with
    (* The tool that ended the turn delivered its own message. What the model
       wrote beside it stays in the record of the run. *)
    | Terminal_effect_settled -> ""
    | Visible_reply | Continuation_checkpoint | Input_restart
    | Awaiting_gate_approval | Handed_to_next_turn | No_visible_reply ->
      redact_text answer.text
  in
  { visible_reply
  ; turn_outcome = answer.turn_outcome
  ; turn_ref = answer.turn_ref
  ; delivered_to = answer.delivered_to
  }
;;

let persisted_error_reply err =
  let detail =
    match Keeper_request_failure.sanitize_person_text (String.trim err) with
    | "" -> "unknown error"
    | trimmed -> trimmed
  in
  "Keeper request failed: " ^ detail

(* A failure after the turn cannot undo a message that a tool delivered. *)
let projection_failure_issue reply =
  let evidence = match reply.delivered_to with
    | Some _ -> Connector_laws.Committed
    | None -> Connector_laws.Uncertain
  in
  Connector_laws.notice Unspecified evidence
