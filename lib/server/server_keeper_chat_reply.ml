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

let keeper_stream_disposition_of_result :
  Tool_result.result ->
  (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition =
  function
  | Tool_result.Completed _ -> Tool_result.Completed ()
  | Tool_result.Deferred _ -> Tool_result.Deferred ()
  | Tool_result.Failed { class_; _ } -> Tool_result.Failed class_

let keeper_stream_success = function
  | Tool_result.Completed () | Tool_result.Deferred () -> true
  | Tool_result.Failed _ -> false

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

(** Execute keeper dispatch with real-time streaming.
    Calls the private direct-delivery stream which forwards MODEL text deltas to [on_text_delta].
    Projects the typed keeper result into the local HTTP stream response pair.
    No external timeout — keeper internal limits control duration
    (aligned with MCP path, see mcp_server_eio_call_tool.ml:139-143). *)
type stream_dispatch =
  { body : string
  ; disposition : (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition
  ; terminal_failure : (Keeper_request_failure.t * Ids.Turn_ref.t option) option
  ; reply_capture : Keeper_reply_capture.t option
  }

let execute_keeper_stream_tool_streaming
      ~sw
      ~clock
      ?on_event
      ?on_tool_stream_observation
      ?on_tool_result_ready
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
      ~on_text_delta
  =
  let workspace_scope = Mcp_server.workspace_scope state in
  let config = workspace_scope.config in
  let timer = Keeper_timing.start () in
  let ({ body; disposition; _ } as dispatched) =
    (* Every failure here is a typed value first; its summary is what the
       string-shaped stream and row API still take. *)
    let failed failure_class cause =
      let failure = { Keeper_request_failure.cause } in
      { body = Keeper_request_failure.summary failure
      ; disposition = Tool_result.Failed failure_class
      ; terminal_failure = Some (failure, None)
      ; reply_capture = None
      }
    in
    try
      let keeper_ctx : _ Keeper_tool_surface.context =
        {
          config;
          agent_name;
          sw;
          clock;
          proc_mgr = state.Mcp_server.proc_mgr;
          net = state.Mcp_server.net;
          publication_recovery_provider =
            Mcp_server.publication_recovery_availability_provider state;
        }
      in
      let dispatched =
        Keeper_tool_surface.dispatch_keeper_msg_stream_admitted
          ~operation_id
          ~admission_token
          ~on_text_delta
          ?on_event
          ?on_tool_stream_observation
          ?on_tool_result_ready
          ?approval_gate
          keeper_ctx
          ~continuation_channel
          ~chat_writer
          ~message
          ~input_speaker
          ~input_writers
          ~input_marker
      in
      match dispatched with
      | Some (Keeper_turn.Turn_settled { result; reply_capture }) ->
          { body = Tool_result.message result
          ; disposition = keeper_stream_disposition_of_result result
          ; terminal_failure = None
          ; reply_capture
          }
      | Some (Keeper_turn.Turn_failed { result; failure; turn_ref }) ->
          (* The turn already decided why it failed, and the value crossed
             this boundary as a value. The stream renders it once here
             instead of each producer formatting its own sentence, while
             preserving the typed failure and turn_ref for row persistence. *)
          { body = Keeper_request_failure.summary failure
          ; disposition = keeper_stream_disposition_of_result result
          ; terminal_failure = Some (failure, turn_ref)
          ; reply_capture = None
          }
      | None -> failed Tool_result.Runtime_failure Keeper_request_failure.Dispatch_unavailable
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Workspace.Not_initialized ->
        failed Tool_result.Runtime_failure Keeper_request_failure.Server_not_initialized
    | exn when Keeper_registry_types.is_operator_interrupt exn ->
        (* #28810: operator-requested turn interrupt is a typed cancellation,
           not a crash. The guard covers every Eio delivery shape — bare,
           [Finally_raised], [Multiple] — while genuinely cancelled fibers
           re-raise above (#28868 review). *)
        Log.Mcp.info "tools/call interrupted by operator (stream)";
        failed Tool_result.Operator_cancelled Keeper_request_failure.Operator_cancelled
    | exn ->
        let err = Printexc.to_string exn in
        Log.Mcp.error "tools/call crashed (stream): %s" err;
        failed
          Tool_result.Runtime_failure
          (Keeper_request_failure.Raised
             { site = Keeper_request_failure.Stream_dispatch; exn = err })
  in
  let success = keeper_stream_success disposition in
  let duration_ms = Keeper_timing.elapsed_duration_ms timer in
      let error_detail =
        if success then None
        else Some (keeper_tool_failure_error_detail ~duration_ms ~error_body:body)
      in
      Audit_log.log_tool_call config
        ~agent_id:agent_name ~tool_name:"masc_keeper_msg" ~success
        ~error_msg:error_detail ();
      (match disposition with
       | Tool_result.Failed failure_class ->
         (* SSOT: the failure class owns its log level (Runtime_failure ->
            Error, the rest -> Warn). This site was the last Error hardcode;
            the MCP twin already routes through the helper (#28878 review). *)
         Log.Keeper.emit (Tool_result.log_level_of_failure_class failure_class)
           ~details:
             (keeper_tool_failure_log_details ~tool_name:"masc_keeper_msg"
                ~agent_name ~duration_ms ~streaming:true ~error_body:body
                ~failure_class)
           "keeper tool call failed: masc_keeper_msg"
       | Tool_result.Completed () | Tool_result.Deferred () -> ());
      (match state.Mcp_server.fs with
       | Some fs ->
           (try
              let telemetry_error_kind =
                if success then None
                else Telemetry_eio.error_kind_of_string "tool_failure"
              in
              let telemetry_failure_class =
                match disposition with
                | Tool_result.Failed failure_class -> Some failure_class
                | Tool_result.Completed () | Tool_result.Deferred () -> None
              in
              Telemetry_eio.track_tool_called ~fs config
                ~tool_name:"masc_keeper_msg" ~agent_id:agent_name ~success
                ~duration_ms
                ~source:(Tool_registry.string_of_source Agent_internal)
                ?failure_class:telemetry_failure_class
                ?error_kind:telemetry_error_kind ?error_message:error_detail ()
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn ->
              Log.Misc.error "telemetry tracking failed: %s"
                (Printexc.to_string exn))
       | None -> ());
      Tool_registry.record_call_if_known ~source:Agent_internal
        ~tool_name:"masc_keeper_msg"
        ~disposition
        ~duration_ms
        ();
      (* Carry the full disposition, not a collapsed bool: the queued-outcome
         consumer needs the failure class to keep an operator interrupt from
         being written as a crash (#28868 review P0). *)
      dispatched

type canonical_reply_payload_error =
  | Malformed_reply_json of { parser_detail : string }
  | Reply_payload_not_object
  | Missing_payload_field of string
  | Duplicate_payload_field of string
  | Invalid_payload_field_type of string
  | Unknown_turn_outcome
  | Invalid_turn_ref
  | Invalid_external_effect_target of string

type canonical_reply_payload =
  { payload_json : Yojson.Safe.t
  ; turn_outcome : Keeper_turn_outcome.t
  ; turn_ref : Ids.Turn_ref.t
  ; external_effect_target : Keeper_surface_post.delivery_target option
  ; visible_reply : string
  ; poll_body : string
  }

let canonical_reply_payload_error_to_string = function
  | Malformed_reply_json _ -> "keeper reply payload is not valid JSON"
  | Reply_payload_not_object -> "keeper reply payload must be a JSON object"
  | Missing_payload_field field ->
    Printf.sprintf "keeper reply payload is missing required field %s" field
  | Duplicate_payload_field field ->
    Printf.sprintf "keeper reply payload contains duplicate field %s" field
  | Invalid_payload_field_type field ->
    Printf.sprintf "keeper reply payload field %s must be a string" field
  | Unknown_turn_outcome ->
    "keeper reply payload contains an unknown turn_outcome"
  | Invalid_turn_ref -> "keeper reply payload contains an invalid turn_ref"
  | Invalid_external_effect_target detail ->
    Printf.sprintf
      "keeper reply payload carries an invalid external_effect_target: %s"
      detail
;;

let required_unique_string_field field fields =
  match
    List.filter_map
      (fun (key, value) -> if String.equal key field then Some value else None)
      fields
  with
  | [] -> Error (Missing_payload_field field)
  | [ `String value ] -> Ok value
  | [ _ ] -> Error (Invalid_payload_field_type field)
  | _ -> Error (Duplicate_payload_field field)
;;

let assoc_replace key value fields =
  (key, value)
  :: List.filter (fun (field_key, _) -> not (String.equal field_key key)) fields
;;

(* This is the public HTTP/chat projection, not the provider response or replay
   policy. A settled terminal tool owns delivery; its receipt remains public,
   while the model's accompanying words remain in the source run diagnostics. *)
let public_reply_of_outcome ~turn_outcome ~reply =
  match (turn_outcome : Keeper_turn_outcome.t) with
  | Terminal_effect_settled -> None
  | Visible_reply | Continuation_checkpoint | Input_restart
  | Awaiting_gate_approval | Handed_to_next_turn | No_visible_reply -> Some reply

let canonical_reply_payload_of_body ~redact_text body =
  let open Result.Syntax in
  let* fields =
    match Yojson.Safe.from_string body with
    | `Assoc fields -> Ok fields
    | _ -> Error Reply_payload_not_object
    | exception Yojson.Json_error parser_detail ->
      Error (Malformed_reply_json { parser_detail })
  in
  let* reply_raw = required_unique_string_field "reply" fields in
  let* outcome_label =
    required_unique_string_field Keeper_turn_outcome.wire_key fields
  in
  let* turn_outcome =
    match Keeper_turn_outcome.of_label outcome_label with
    | Some outcome -> Ok outcome
    | None -> Error Unknown_turn_outcome
  in
  let* turn_ref_raw =
    required_unique_string_field Keeper_turn_outcome.turn_ref_wire_key fields
  in
  let* turn_ref =
    match Ids.Turn_ref.of_string turn_ref_raw with
    | Some turn_ref -> Ok turn_ref
    | None -> Error Invalid_turn_ref
  in
  let* external_effect_target =
    (* A surface post can finish before the operation yields. Its delivery
       receipt remains evidence without overriding the continuation boundary
       or making the durable direct operation successful. *)
    let receipt_required, receipt_allowed =
      match turn_outcome with
      | Keeper_turn_outcome.Terminal_effect_settled -> true, true
      | Keeper_turn_outcome.Continuation_checkpoint -> false, true
      | Keeper_turn_outcome.Input_restart
      | Keeper_turn_outcome.Visible_reply
      | Keeper_turn_outcome.Awaiting_gate_approval
      | Keeper_turn_outcome.Handed_to_next_turn
      | Keeper_turn_outcome.No_visible_reply -> false, false
    in
    let values_of key =
      List.filter_map
        (fun (field, value) ->
           if String.equal field key then Some value else None)
        fields
    in
    match values_of Keeper_surface_post.delivery_target_wire_key with
    | [] ->
      if receipt_required
      then
        Error
          (Missing_payload_field Keeper_surface_post.delivery_target_wire_key)
      else Ok None
    | [ value ] ->
      if not receipt_allowed
      then
        Error
          (Invalid_external_effect_target
             (Printf.sprintf
                "present on turn_outcome %s"
                (Keeper_turn_outcome.to_label turn_outcome)))
      else (
        match Keeper_surface_post.delivery_target_of_yojson value with
        | Ok target -> Ok (Some target)
        | Error detail -> Error (Invalid_external_effect_target detail))
    | _ ->
      Error
        (Duplicate_payload_field Keeper_surface_post.delivery_target_wire_key)
  in
  let visible_reply =
    match public_reply_of_outcome ~turn_outcome ~reply:reply_raw with
    | None -> "" (* The public wire requires a reply string beside its typed outcome. *)
    | Some reply -> redact_text reply
  in
  let payload_json =
    `Assoc (assoc_replace "reply" (`String visible_reply) fields)
  in
  Ok
    { payload_json
    ; turn_outcome
    ; turn_ref
    ; external_effect_target
    ; visible_reply
    ; poll_body = Yojson.Safe.to_string payload_json
    }
;;

(* Which part of the reply contract the projection refused. The detail keeps
   the producer's own sentence; this says what the screen can match on. *)
let reply_contract_field_of_payload_error
  : canonical_reply_payload_error -> Keeper_request_failure.reply_contract_field
  = function
  | Malformed_reply_json _
  | Reply_payload_not_object
  | Missing_payload_field _
  | Duplicate_payload_field _
  | Invalid_payload_field_type _ -> Keeper_request_failure.Reply_payload
  | Unknown_turn_outcome -> Keeper_request_failure.Turn_outcome
  | Invalid_turn_ref -> Keeper_request_failure.Turn_ref
  | Invalid_external_effect_target _ -> Keeper_request_failure.External_effect_target
;;

let persisted_error_reply err =
  let detail =
    match Keeper_request_failure.sanitize_person_text (String.trim err) with
    | "" -> "unknown error"
    | trimmed -> trimmed
  in
  "Keeper request failed: " ^ detail

let turn_ref_of_body_opt body =
  try
    match Yojson.Safe.from_string body with
    | `Assoc fields ->
      (match List.filter (fun (key, _) -> String.equal key "turn_ref") fields with
       | [ (_, `String raw) ] -> Ids.Turn_ref.of_string raw
       | _ -> None)
    | _ -> None
  with
  | Yojson.Json_error _ -> None

(* The two answers this returns are causes, not sentences: the contract
   refused the payload, or the turn produced nothing to show. *)
let direct_reply_terminal_error ?(has_visible_blocks = false) payload_json_opt visible_reply
  : Keeper_request_failure.cause option
  =
  let empty_direct_reply =
    Keeper_request_failure.No_visible_reply
      { stage = Keeper_request_failure.Terminal_projection
      ; had_blocks = has_visible_blocks
      }
  in
  match Keeper_turn_outcome.of_reply_payload payload_json_opt with
  | Error error ->
    Some
      (Keeper_request_failure.Reply_contract_rejected
         { field = Keeper_request_failure.Turn_outcome
         ; detail =
             "Keeper reply contract error: "
             ^ Keeper_turn_outcome.decode_error_to_string error
         })
  | Ok turn_outcome ->
    (match
       turn_outcome, String_util.trim_nonempty visible_reply, has_visible_blocks
     with
     | Keeper_turn_outcome.Continuation_checkpoint, _, _ -> None
     | Keeper_turn_outcome.Input_restart, _, _ -> None
     | Keeper_turn_outcome.Terminal_effect_settled, _, _ -> None
     | Keeper_turn_outcome.Awaiting_gate_approval, _, _ -> None
     | Keeper_turn_outcome.Handed_to_next_turn, _, _ -> None
     | Keeper_turn_outcome.No_visible_reply, _, true -> None
     | Keeper_turn_outcome.Visible_reply, None, true -> None
     | Keeper_turn_outcome.No_visible_reply, _, false -> Some empty_direct_reply
     | Keeper_turn_outcome.Visible_reply, None, false -> Some empty_direct_reply
     | Keeper_turn_outcome.Visible_reply, Some _, _ -> None)

let persisted_reply_blocks ~reply ~turn_outcome media_blocks =
  let words_with_media () =
    Option.map (fun media -> Keeper_chat_blocks.parse_text_to_blocks reply @ media) media_blocks
  in
  match turn_outcome, media_blocks with
  | Keeper_turn_outcome.Continuation_checkpoint, Some media_blocks ->
    Some
      (Keeper_chat_blocks.Status
         { kind = Keeper_chat_blocks.Continuation_checkpoint }
       :: media_blocks)
  | Keeper_turn_outcome.Continuation_checkpoint, None ->
    Some
      [ Keeper_chat_blocks.Status
          { kind = Keeper_chat_blocks.Continuation_checkpoint }
      ]
  | Keeper_turn_outcome.Awaiting_gate_approval, _ when String.trim reply <> "" ->
    words_with_media ()
  | Keeper_turn_outcome.Awaiting_gate_approval, media_blocks ->
    Some
      (Keeper_chat_blocks.Status
         { kind = Keeper_chat_blocks.Awaiting_gate_approval }
       :: Option.value media_blocks ~default:[])
  | Keeper_turn_outcome.Visible_reply, _ -> words_with_media ()
  | ( Keeper_turn_outcome.Input_restart
    | Keeper_turn_outcome.Terminal_effect_settled
    | Keeper_turn_outcome.Handed_to_next_turn
    | Keeper_turn_outcome.No_visible_reply ), media_blocks -> media_blocks

(* Only a canonical reply can supply a confirmed delivery target. An
   unsuccessful later projection cannot undo the work it acknowledged. *)
let projection_failure_issue (reply : canonical_reply_payload) =
  let evidence = match reply.external_effect_target with
    | Some _ -> Connector_laws.Committed
    | None -> Connector_laws.Uncertain
  in
  Connector_laws.notice Unspecified evidence

type keeper_stream_terminal_status =
  | Stream_done of canonical_reply_payload
  | Stream_error of Keeper_chat_notice.t
  | Stream_rejected of Keeper_chat_notice.t

type keeper_request_terminal_status =
  | Request_stream of keeper_stream_terminal_status

let keeper_stream_terminal_status_to_string = function
  | Stream_done _ -> "done"
  | Stream_error _ -> "error"
  | Stream_rejected _ -> "rejected"
;;

let keeper_request_terminal_status_to_string = function
  | Request_stream status -> keeper_stream_terminal_status_to_string status
;;

let keeper_request_terminal_status_is_routine = function
  | Request_stream (Stream_done _) -> true
  | Request_stream (Stream_error _ | Stream_rejected _) -> false
;;
