(** Telemetry helpers for keeper tool AGENT_CORE handler execution.

    SSE broadcast, decision-log append, and event JSON construction.
    Isolated to keep the handler skeleton focused on control flow. *)

let is_board_tool tool_name = Option.is_some (Tool_name.Board_name.of_string tool_name)

let public_board_occurrence_fields fields =
  List.filter (fun (key, _) ->
    match key with
    | "tool_use_id" | "turn" | "planned_index" | "batch_index" | "batch_size"
    | "execution_mode" -> true
    | _ -> false) fields
  @ [ "tool_io_redacted", `Bool true ]

let keeper_tool_call_event_json
      ~keeper_name
      ~keeper_turn_id
      ~tool_name
      ~duration_ms
      ~disposition
      ?error_text
      ?(extra_fields = [])
      ~ts
      ()
  =
  let error_text, extra_fields =
    if is_board_tool tool_name then None, public_board_occurrence_fields extra_fields
    else error_text, extra_fields
  in
  let fields =
    [ "type", `String "keeper_tool_call"
    ; "name", `String keeper_name
    ; "keeper_turn_id", Json_encode.int_opt keeper_turn_id
    ; "tool_name", `String tool_name
    ; "duration_ms", `Int duration_ms
    ; "disposition", `String (Tool_result.string_of_disposition disposition)
    ; "ts_unix", `Float ts
    ]
  in
  let fields =
    match error_text with
    | Some error_text -> fields @ [ "error_text", `String error_text ]
    | None -> fields
  in
  `Assoc (fields @ extra_fields)
;;

let string_preview_field key = function
  | Some value when String.trim value <> "" -> [ key, `String value ]
  | Some _ | None -> []
;;

let json_field key = function
  | Some value -> [ key, value ]
  | None -> []
;;

let tool_io_preview_fields ~tool_name ~input ?output () =
  if is_board_tool tool_name then [ "tool_io_redacted", `Bool true ]
  else
  Domain_pool_ref.submit_cpu_to_end_or_inline ~name:__FUNCTION__ @@ fun () ->
  let input_preview = Observability_redact.redact_tool_input ~tool_name input in
  let output_preview =
    match output with
    | Some output -> Observability_redact.redact_tool_output ~tool_name output
    | None -> None
  in
  let input_json = Observability_redact.redacted_tool_input_json ~tool_name input in
  let output_json =
    match output with
    | Some output -> Observability_redact.redacted_tool_output_json ~tool_name output
    | None -> None
  in
  json_field "tool_args" input_json
  @ json_field "tool_result" output_json
  @ string_preview_field "tool_args_preview" input_preview
  @ string_preview_field "tool_output_preview" output_preview
;;

let agent_core_invocation_fields = function
  | None -> []
  | Some invocation ->
    let schedule = Agent_core.Tool_contract.Invocation.schedule invocation in
    [ "tool_use_id", `String (Agent_core.Tool_contract.Invocation.tool_use_id invocation)
    ; "turn", `Int (Agent_core.Tool_contract.Invocation.turn invocation)
    ; "planned_index", `Int schedule.planned_index
    ; "batch_index", `Int schedule.batch_index
    ; "batch_size", `Int schedule.batch_size
    ; ( "execution_mode"
      , Agent_core.Tool_contract.execution_mode_to_yojson schedule.execution_mode )
    ]
;;

let broadcast_keeper_tool_call_event
      ~keeper_name
      ~keeper_turn_id
      ~tool_name
      ~duration_ms
      ~disposition
      ?error_text
      ?(extra_fields = [])
      ~site
      ~ts
      ()
  =
  try
    Option.iter
      (fun about ->
        Sse.broadcast ~about
          (keeper_tool_call_event_json
             ~keeper_name
             ~keeper_turn_id
             ~tool_name
             ~duration_ms
             ~disposition
             ?error_text
             ~extra_fields
             ~ts
             ()))
      (Keeper_event_topic.of_keeper_name keeper_name)
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string SseBroadcastFailures)
      ~labels:[ "keeper", keeper_name ]
      ();
    Log.Keeper.warn
      "keeper tool-call SSE broadcast failed: keeper=%s tool=%s site=%s err=%s"
      keeper_name
      tool_name
      site
      (Printexc.to_string exn)
;;

let append_tool_exec_decision_log ~config ~keeper_name ~site entry =
  try
    Keeper_types_support.append_decision_record config keeper_name entry
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string DecisionAuditFlushFailures)
      ~labels:[ "keeper", keeper_name ]
      ();
    Log.Keeper.warn
      "keeper tool execution decision-log append failed: keeper=%s site=%s err=%s"
      keeper_name
      site
      (Printexc.to_string exn)
;;

type origin = Validation | Execution | Raised

let failure_detail text =
  (* A command can return an entire file. Truncate first so UTF-8 repair
     only scans the bounded prefix and repairs cuts inside code points. *)
  Observability_redact.redact_preview ~max_len:Common.max_tool_result_wire_bytes text
  |> Safe_ops.sanitize_text_utf8
;;

let site_of origin (result : Tool_result.result) =
  match origin with
  | Validation -> "input_validation"
  | Raised -> "exception"
  | Execution ->
    (match result with
     | Completed _ -> "success"
     | Deferred _ -> "deferred"
     | Failed _ -> "error_result")
;;

let publish ~origin ~config ~keeper_name ~keeper_turn_id ~input ~output
      ~agent_core_invocation ?already_observed_by result =
  let tool_name = Tool_result.tool_name result in
  let site = site_of origin result in
  let duration_ms = Keeper_timing.integer_ms (Tool_result.duration_ms result) in
  let report component f =
    try f () with
    | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn ->
      raise exn
    | exn ->
      Log.Keeper.warn "tool reporting failed: keeper=%s tool=%s site=%s component=%s err=%s"
        keeper_name tool_name site component (failure_detail (Printexc.to_string exn))
  in
  report "registry" (fun () ->
    Keeper_registry.record_tool_use ~base_path:config.Workspace.base_path keeper_name
      ~tool_name ~disposition:result);
  report "usage" (fun () ->
    Keeper_tools_agent_core.record_keeper_internal_tool_call
      ~tool_name ~disposition:result ~duration_ms);
  (* [Tool_dispatch.guarded_keeper_dispatch] leaves observation to this
     bridge. The Lane Addon may already have delivered this completion to
     its own observer. *)
  Tool_dispatch.run_dispatch_observers ?already_observed_by
    Dispatch_outcome.Handled (Some result);
  let ts = Time_compat.now () in
  let invocation_fields = agent_core_invocation_fields agent_core_invocation in
  let error_text, diagnostics =
    match result with
    | Tool_result.Completed _ | Deferred _ -> None, []
    | Failed failure ->
      let detail = match origin with
        | Raised -> output
        | Execution | Validation -> failure_detail output
      in
      report "failure" (fun () ->
        Otel_metric_store.inc_counter
          Keeper_metrics.(to_string ToolsAgent_coreFailures)
          ~labels:[ "tool", tool_name; "site", site ] ();
        match origin with
        | Validation -> ()
        | Raised -> Log.Keeper.error "tool %s failed: %s" tool_name detail
        | Execution ->
          Log.Keeper.emit (Tool_result.log_level_of_failure_class failure.class_)
            (Printf.sprintf "tool %s returned error result: %s" tool_name detail));
      let key = match origin with
        | Execution -> "error_preview"
        | Raised | Validation -> "error"
      in
      Some detail, [key, `String detail]
  in
  report "event" (fun () ->
    let extra_fields =
      tool_io_preview_fields ~tool_name ~input ~output () @ invocation_fields
    in
    broadcast_keeper_tool_call_event ~keeper_name ~keeper_turn_id ~tool_name ~duration_ms
      ~disposition:result ?error_text ~extra_fields ~site ~ts ());
  report "decision" (fun () ->
    let result_bytes = Tool_result.with_message result String.length in
    append_tool_exec_decision_log ~config ~keeper_name ~site
      (`Assoc
         ([ "ts_unix", `Float ts
          ; "event", `String "tool_exec"
          ; "keeper_name", `String keeper_name
          ; "tool", `String tool_name
          ; "duration_ms", `Int duration_ms
          ; "result_bytes", `Int result_bytes
          ; "disposition", `String (Tool_result.string_of_disposition result)
          ] @ diagnostics @ invocation_fields));
    match origin with
    | Validation -> ()
    | Execution | Raised ->
      Option.iter (fun invocation ->
        Keeper_tool_call_log.set_truncation_info ~invocation ~original_bytes:result_bytes ())
        agent_core_invocation)
;;
