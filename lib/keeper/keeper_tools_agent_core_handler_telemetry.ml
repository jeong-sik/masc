(** Telemetry helpers for keeper tool AGENT_CORE handler execution.

    Reports one finished call to the usage counters, the dispatch observers,
    the live event and the decision log. Isolated to keep the handler skeleton
    focused on control flow. *)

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

let publish ~origin ~config ~keeper_name ~keeper_turn_id ~output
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
  let diagnostics =
    match result with
    | Tool_result.Completed _ | Deferred _ -> []
    | Failed _ ->
      let detail = match origin with
        | Raised -> output
        | Execution | Validation -> failure_detail output
      in
      report "failure" (fun () ->
        Otel_metric_store.inc_counter
          Keeper_metrics.(to_string ToolsAgent_coreFailures)
          ~labels:[ "tool", tool_name; "site", site ] ());
      let key = match origin with
        | Execution -> "error_preview"
        | Raised | Validation -> "error"
      in
      [key, `String detail]
  in
  Keeper_tool_call_broadcast.ended ~keeper_name ~keeper_turn_id ~tool_name ~duration_ms
    ~disposition:result ~agent_core_invocation ~ts_unix:ts;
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
          ]
          @ diagnostics
          @ Keeper_tool_call_broadcast.invocation_fields agent_core_invocation));
    match origin with
    | Validation -> ()
    | Execution | Raised ->
      Option.iter (fun invocation ->
        Keeper_tool_invocation.carry invocation (fun carried ->
          { carried with output_bytes = Some result_bytes }))
        agent_core_invocation)
;;
