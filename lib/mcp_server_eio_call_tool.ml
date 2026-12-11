(** Mcp_server_eio_call_tool — Tool call handler and result envelope

    Extracted from mcp_server_eio.ml.
    Handles tools/call JSON-RPC method: single dispatch, result envelope,
    telemetry, and audit logging. Per-tool timeout was
    removed (2026-06-08 fleet-wide cleanup); the tool itself is
    responsible for any hang protection. *)

type tool_profile = Mcp_server_eio_types.tool_profile =
  | Full
  | Managed_agent
  | Operator_remote
  | Seat

(* Delegate to the single canonical definition rather than re-declaring the
   exception→severity match (it previously drifted as a verbatim copy in two
   modules; [Mcp_server_eio_execute] already delegates the same way). The
   severity is derived from the exception class — see
   [Mcp_server_eio_helpers.mcp_exn_level_and_tag]. *)

(* A result's model-visible blocks when it has them. [None] is a text-only
   result, whose message is the whole content. *)
let content_blocks_of_result : Tool_result.result -> Llm_provider.Types.content_block list option =
  function
  | Tool_result.Completed { content_blocks; _ } -> content_blocks
  | Tool_result.Deferred _ | Tool_result.Failed _ -> None

let status_of_result : Tool_result.result -> string = function
  | Tool_result.Completed _ -> "ok"
  | (Tool_result.Deferred _ as result) -> Tool_result.string_of_disposition result
  | Tool_result.Failed _ -> "error"
;;

let structured_content_of_result ~protocol (result : Tool_result.result) : Yojson.Safe.t option =
  let data = Tool_result.data result in
  match protocol with
  | Mcp_transport_protocol.Stateless_protocol _ -> Some data
  | Mcp_transport_protocol.Legacy_protocol ->
    (match data with
     | `Assoc _ -> Some data
     | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None)
;;

let activity_preview_string value =
  value
  |> Safe_ops.sanitize_text_utf8
  |> Observability_redact.redact_preview
  |> Safe_ops.sanitize_text_utf8

let activity_plain_string value = Safe_ops.sanitize_text_utf8 value

let activity_tool_called_payload ~tool_name ~success ~duration_ms ~source
    ?error_detail ?tool_args_preview arguments =
  (* This activity is broadcast to every observer. Board requests can name or
     contain Direct posts, including when the tool returns an error. Keep the
     operation observable, but never publish its request or error text here.
     The request's own retained execution record remains the detailed source. *)
  let arguments, error_detail, tool_args_preview, board_io_redacted =
    match Tool_name.Board_name.of_string tool_name with
    | Some _ -> `Assoc [], None, None, true
    | None -> arguments, error_detail, tool_args_preview, false
  in
  let activity_string_field key =
    match Safe_ops.json_string_opt key arguments with
    | Some value ->
        let preview = activity_preview_string value in
        if String.trim preview <> "" then Some (key, `String preview) else None
    | None -> None
  in
  let activity_int_field key =
    match Safe_ops.json_int_opt key arguments with
    | Some value -> Some (key, `Int value)
    | None -> None
  in
  `Assoc
    ([
       ("tool_name", `String (activity_plain_string tool_name));
       ("success", `Bool success);
       ("duration_ms", `Int duration_ms);
       ("source", `String (activity_plain_string source));
       ( "error",
         match error_detail with
         | Some e -> `String (activity_plain_string e)
         | None -> `Null );
       ( "tool_args_preview",
         match tool_args_preview with
         | Some preview -> `String (activity_plain_string preview)
         | None -> `Null );
     ]
     @ (if board_io_redacted then ["tool_io_redacted", `Bool true] else [])
     @ List.filter_map activity_string_field
         [
           "cmd";
           "task_id";
           "repo";
           "path";
           "message";
           "branch";
           "branch_name";
           "title";
           "session_id";
           "operation_id";
           "verification_id";
         ]
     @ List.filter_map activity_int_field [ "pr_number"; "issue_number" ])
  |> Safe_ops.sanitize_json_utf8

let option_label key = function
  | Some value when String.trim value <> "" -> [ key, value ]
  | Some _ | None -> []
;;

let mcp_server_operation_duration_labels ~tool_name ~success context =
  let transport =
    match context.Otel_dispatch_hook.transport with
    | None -> []
    | Some transport ->
      option_label
        Otel_genai.Mcp_attr_key.network_protocol_name
        transport.network_protocol_name
      @ option_label
          Otel_genai.Mcp_attr_key.network_protocol_version
          transport.network_protocol_version
      @ option_label
          Otel_genai.Mcp_attr_key.network_transport
          transport.network_transport
  in
  [ Otel_genai.Mcp_attr_key.mcp_method_name, Otel_genai.Mcp_value.tools_call_method
  ; Otel_genai.Attr_key.gen_ai_operation_name, "execute_tool"
  ]
  @ option_label Otel_genai.Attr_key.gen_ai_tool_name (Some tool_name)
  @ option_label
      Otel_genai.Mcp_attr_key.mcp_protocol_version
      context.mcp_protocol_version
  @ transport
  @
  if success
  then []
  else
    [ Otel_genai.Mcp_attr_key.error_type, Otel_genai.Mcp_value.tool_error_type ]
;;

let record_mcp_server_operation_duration_sample ~tool_name ~success ~duration_seconds =
  match Otel_dispatch_hook.current_request_context () with
  | None -> ()
  | Some context ->
    Otel_metric_store.observe_histogram
      Otel_genai.Mcp_metric_name.server_operation_duration
      ~labels:(mcp_server_operation_duration_labels ~tool_name ~success context)
      duration_seconds
;;

let record_mcp_server_operation_duration result ~duration_ms =
  record_mcp_server_operation_duration_sample
    ~tool_name:(Tool_result.tool_name result)
    ~success:(not (Tool_result.is_failed result))
    ~duration_seconds:(float_of_int duration_ms /. 1000.0)
;;

let failure_observation ~duration_ms
    : Tool_result.result -> (Tool_result.tool_failure_class * string) option
  = function
  | Tool_result.Failed { class_; message; _ } ->
    let truncated =
      let error_preview_max = 200 in
      String_util.utf8_safe ~max_bytes:(error_preview_max + 3) ~suffix:"..." message
      |> String_util.to_string
    in
    Some (class_, Printf.sprintf "duration_ms=%d|detail=%s" duration_ms truncated)
  | Tool_result.Completed _ | Tool_result.Deferred _ -> None
;;

module For_testing = struct
  let activity_tool_called_payload = activity_tool_called_payload
  let failure_observation = failure_observation
  let record_mcp_server_operation_duration = record_mcp_server_operation_duration
  let record_mcp_server_operation_duration_sample =
    record_mcp_server_operation_duration_sample
end

let nonempty_string_opt = function
  | Some value ->
      let trimmed = String.trim value in
      if trimmed = "" then None else Some trimmed
  | None -> None

type keeper_runtime_mcp_log_context = {
  keeper_name : string;
  agent_name : string option;
  model : string;
  trace_id : string option;
  session_id : string option;
  turn : int option;
  keeper_turn_id : int option;
  task_id : string option;
  sandbox_profile : string option;
  sandbox_root : string option;
  sandbox_roots : string list option;
  network_mode : Keeper_types_profile_sandbox.network_mode option;
  runtime_profile : string option;
}

let runtime_mcp_keeper_log_context_of_entry
    ?mcp_session_id
    (entry : Keeper_registry.registry_entry)
    ~(arguments : Yojson.Safe.t) : keeper_runtime_mcp_log_context =
  let trace_id =
    Keeper_id.Trace_id.to_string entry.meta.runtime.trace_id
  in
  let model = "runtime" in
  let session_id =
    match Json_util.get_string_nonempty arguments "session_id" with
    | Some _ as session_id -> session_id
    | None ->
        (match nonempty_string_opt mcp_session_id with
         | Some _ as session_id -> session_id
         | None -> Some trace_id)
  in
  let turn =
    match entry.current_turn_observation with
    | Some obs -> Some obs.turn_id
    | None -> None
  in
  let config = Workspace.default_config entry.base_path in
  {
    keeper_name = entry.name;
    agent_name = Some entry.name;
    model;
    trace_id = Some trace_id;
    session_id;
    turn;
    keeper_turn_id = turn;
    task_id = Option.map Keeper_id.Task_id.to_string entry.meta.current_task_id;
    sandbox_profile =
      Some (Keeper_types_profile_sandbox.sandbox_profile_to_string entry.meta.sandbox_profile);
    sandbox_root =
      Some (Keeper_sandbox.host_root_abs_of_meta ~config entry.meta);
    sandbox_roots =
      Some (Keeper_alerting_path.sandbox_roots ~meta:entry.meta);
    network_mode =
      Some entry.meta.network_mode;
    runtime_profile =
      (try Some (Keeper_meta_contract.runtime_id_of_meta entry.meta)
       with Failure _ -> None);
  }

let runtime_mcp_keeper_error_preview message =
  let max_chars = 400 in
  let s = String.trim message in
  String_util.utf8_safe ~max_bytes:(max_chars + 3) ~suffix:"..." s
  |> String_util.to_string

let runtime_mcp_keeper_tool_call_sse_payload
    ~(keeper_name : string)
    ~(keeper_turn_id : int option)
    ~(tool_name : string)
    ~(duration_ms : int)
    ~(disposition : ('completed, 'deferred, 'failed) Tool_result.disposition)
    ~(arguments : Yojson.Safe.t)
    ~(message : string) : Yojson.Safe.t =
  let base_fields =
    [
      ("type", `String "keeper_tool_call");
      ("name", `String keeper_name);
      ("keeper_turn_id", Json_util.int_opt_to_json keeper_turn_id);
      ("tool_name", `String tool_name);
      ("duration_ms", `Int duration_ms);
      ("disposition", `String (Tool_result.string_of_disposition disposition));
      ("ts_unix", `Float (Time_compat.now ()));
    ]
  in
  let error_fields =
    match disposition with
    | Tool_result.Completed _ | Tool_result.Deferred _ -> []
    | Tool_result.Failed _ ->
      [ ("error_text", `String (runtime_mcp_keeper_error_preview message)) ]
  in
  let io_fields =
    Keeper_tools_agent_core_handler_telemetry.tool_io_preview_fields
      ~tool_name
      ~input:arguments
      ~output:message
      ()
  in
  `Assoc (base_fields @ error_fields @ io_fields)

let runtime_mcp_masc_root ~base_path =
  match Keeper_tool_call_log.configured_masc_root () with
  | Some masc_root -> masc_root
  | None ->
      let config = Workspace.default_config base_path in
      Workspace.masc_dir config

let record_runtime_mcp_trajectory_coverage_gap
    ~(masc_root : string)
    ~(keeper_name : string)
    ~(trace_id : string)
    ~(stale_reason : string)
    (exn : exn) : unit =
  try
    Telemetry_coverage_gap.record
      ~masc_root
      ~source:"trajectory_tool_call"
      ~producer:"mcp_server_eio_call_tool.runtime_mcp"
      ~durable_store:(Trajectory.trajectory_path masc_root keeper_name trace_id)
      ~dashboard_surface:"/api/v1/keepers/:name/tool-stats"
      ~stale_reason
      ~keeper_name
      ~trace_id
      ~exn
      ()
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | gap_exn ->
      Mcp_server_eio_helpers.log_mcp_exn
        ~label:"runtime MCP trajectory coverage gap append failed"
        gap_exn

let record_runtime_mcp_keeper_trajectory
    (ctx : keeper_runtime_mcp_log_context)
    ~(base_path : string)
    ~(tool_name : string)
    ~(arguments : Yojson.Safe.t)
    ~(endpoint : string option)
    ~(message : string)
    ~(success : bool)
    ~(duration_ms : int)
    ~(execution_id : Ids.Execution_id.t) : unit =
  let trace_id = Option.value ~default:"runtime-mcp" ctx.trace_id in
  let masc_root = runtime_mcp_masc_root ~base_path in
  let safe_input = Observability_redact.redact_json_value arguments in
  let safe_output =
    Observability_redact.redact_preview ~max_len:4000 message
  in
  let turn = Option.value ~default:0 ctx.turn in
  let round =
    Trajectory.next_round
      ~masc_root
      ~keeper_name:ctx.keeper_name
      ~trace_id
      ~turn
  in
  let runtime_contract =
    Keeper_runtime_contract.runtime_observability_contract_json_from_fields
      ~keeper_name:ctx.keeper_name
      ?trace_id:ctx.trace_id
      ?session_id:ctx.session_id
      ?keeper_turn_id:ctx.keeper_turn_id
      ?task_id:ctx.task_id
      ?sandbox_profile:ctx.sandbox_profile
      ?sandbox_root:ctx.sandbox_root
      ?sandbox_roots:ctx.sandbox_roots
      ?network_mode:ctx.network_mode
      ?runtime_profile:ctx.runtime_profile
      ()
  in
  let error = if success then None else Some safe_output in
  let action_radius =
    Keeper_runtime_contract.action_radius_json
      ~tool_name
      ~input:safe_input
      ~duration_ms:(float_of_int duration_ms)
      ?error
      ?sandbox_target:ctx.sandbox_profile
      ?endpoint
      ()
  in
  let now = Time_compat.now () in
  let entry : Trajectory.tool_call_entry =
    {
      ts = now;
      ts_iso = Masc_domain.iso8601_of_unix_seconds now;
      turn;
      round;
      tool_name;
      args_json = Yojson.Safe.to_string safe_input;
      gate_decision = Trajectory.Pass;
      result = Some safe_output;
      duration_ms;
      error;
      execution_id = Some (Ids.Execution_id.to_string execution_id);
    }
  in
  try
    Trajectory.append_entry
      ~runtime_contract
      ~action_radius
      ~masc_root
      ~keeper_name:ctx.keeper_name
      ~trace_id
      entry
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
      record_runtime_mcp_trajectory_coverage_gap
        ~masc_root
        ~keeper_name:ctx.keeper_name
        ~trace_id
        ~stale_reason:"runtime_mcp_trajectory_append_failed"
        exn

let retain_runtime_mcp_observation ~keeper_entry ~tool_name ~arguments ~start_time result =
  match keeper_entry, Tool_schemas_misc.misc_operation_of_tool_name tool_name with
  | Some (entry : Keeper_registry.registry_entry), Some Tool_schemas_misc.Misc_browser_read ->
      Tool_misc_browser_lane.retain_read_result ~base_path:entry.base_path
        ~tool_name ~start_time arguments result
  | (None | Some _), None
  | None, Some Tool_schemas_misc.Misc_browser_read
  | ( (None | Some _)
    , Some
        Tool_schemas_misc.
          ( Misc_lane_declaration_read | Misc_lane_declaration_save | Misc_lane_updates
          | Misc_lane_attach | Misc_lane_inspect | Misc_lane_observe | Misc_lane_slice
          | Misc_lane_detach | Misc_lane_evidence | Misc_lane_act | Misc_lane_action_status
          | Misc_ask | Misc_ask_status | Misc_ask_withdraw | Misc_config | Misc_dashboard
          | Misc_gc | Misc_sandbox_volume_gc
          | Misc_gate_connector_bind | Misc_gate_connector_unbind
          | Misc_keeper_waiting_inventory | Misc_tool_help | Misc_web_fetch
          | Misc_web_search | Misc_browser_tabs | Misc_browser_session | Misc_browser_goto
          | Misc_browser_act | Misc_browser_interact | Misc_msx _
          | Misc_candle_balance | Misc_candle_catalog
          | Misc_candle_purchase | Misc_candle_equip | Misc_candle_gift | Misc_dos_load
          | Misc_dos_meta | Misc_dos_inventory | Misc_dos_eject | Misc_dos_screen
          | Misc_dos_step | Misc_dos_press | Misc_dos_click | Misc_dos_type | Misc_dos_peek
          | Misc_play_room | Misc_dos_pass | Misc_dos_save | Misc_dos_restore
          | Misc_pull_requests ) ) ->
    result
;;

let record_runtime_mcp_keeper_tool_trace
    ?typed_result
    ?mcp_session_id
    (entry : Keeper_registry.registry_entry)
    ~(tool_name : string)
    ~(arguments : Yojson.Safe.t)
    ~(message : string)
    ~(disposition : ('completed, 'deferred, 'failed) Tool_result.disposition)
    ~(execution_id : Ids.Execution_id.t)
    ~(duration_ms : int) : unit =
  let ctx =
    runtime_mcp_keeper_log_context_of_entry
      ?mcp_session_id
      entry
      ~arguments
  in
  let success =
    match disposition with
    | Tool_result.Completed _ | Tool_result.Deferred _ -> true
    | Tool_result.Failed _ -> false
  in
  let wire_outcome =
    match disposition with
    | Tool_result.Completed _ -> Tool_result.Ok
    | Tool_result.Deferred _ -> Tool_result.Unknown
    | Tool_result.Failed _ -> Tool_result.Error
  in
  let endpoint =
    Keeper_tool_call_endpoint.named_by_logged_call ~base_path:entry.base_path
      ~keeper_name:ctx.keeper_name ~tool_name arguments
  in
  (* task-627: the row carries the I/O fingerprints the loop guard's
     cross-cycle seed reads back, computed from the raw input and output the
     same way the live hook computes them. *)
  let progress_io_fingerprints =
    Keeper_tool_progress_identity.digest_tool_io ~base_path:entry.base_path
      ~tool_name
      ~input:arguments
      ~output_text:message ()
  in
  Keeper_tool_call_log.log_call
    ?typed_result
    ~keeper_name:ctx.keeper_name
    ~tool_name
    ~input:arguments
    ~output_text:message
    ~wire_outcome
    ~duration_ms:(float_of_int duration_ms)
    ~model:ctx.model
    ~lane:"runtime_mcp"
    ?agent_name:ctx.agent_name
    ~execution_id
    ?trace_id:ctx.trace_id
    ?session_id:ctx.session_id
    ?turn:ctx.turn
    ?keeper_turn_id:ctx.keeper_turn_id
    ?task_id:ctx.task_id
    ?sandbox_profile:ctx.sandbox_profile
    ?endpoint
    ?sandbox_root:ctx.sandbox_root
      ?sandbox_roots:ctx.sandbox_roots
      ?network_mode:ctx.network_mode
      ?runtime_profile:ctx.runtime_profile
    ~result_bytes:(String.length message)
    ?input_fingerprint:
      (Option.map
         (fun (d : Keeper_tool_progress_identity.io_fingerprints) ->
            d.input_fingerprint)
         progress_io_fingerprints)
    ?output_fingerprint:
      (Option.map
         (fun (d : Keeper_tool_progress_identity.io_fingerprints) ->
            d.output_fingerprint)
         progress_io_fingerprints)
    ();
  (* The receipt above owns retention. Later telemetry cannot undo it. *)
  (try
  record_runtime_mcp_keeper_trajectory
    ctx
    ~base_path:entry.base_path
    ~tool_name
    ~arguments
    ~endpoint
    ~message
    ~success
    ~duration_ms
    ~execution_id;
  Option.iter
    (fun about ->
      Sse.broadcast ~about
        (runtime_mcp_keeper_tool_call_sse_payload
           ~keeper_name:ctx.keeper_name
           ~keeper_turn_id:ctx.keeper_turn_id
           ~tool_name
           ~duration_ms
           ~disposition
           ~arguments
           ~message))
    (Keeper_event_topic.of_keeper_name ctx.keeper_name)
   with Eio.Cancel.Cancelled _ as exn -> raise exn | exn ->
     Mcp_server_eio_helpers.log_mcp_exn ~label:"runtime MCP post-commit telemetry failed" exn)

(** Resolve managed agent tool call to canonical operation *)
(* The protocol layer answers this with Invalid_params rather than a generic
   failure. It used to tell the two apart by prefix-matching the message of an
   [Invalid_argument] -- the sentinel text was the whole contract, written once
   at the raise and once at the catch, and a reword on either side would have
   quietly downgraded the answer with nothing going red. *)
exception Managed_agent_translation_failed of string

type board_recording_reason = Recording_confirmation_unavailable

type board_action_recording =
  | Recording_confirmed of Ids.Execution_id.t
  | Recording_unconfirmed of
      { execution_id : Ids.Execution_id.t
      ; reason : board_recording_reason
      }

let board_action_recording_to_yojson = function
  | Recording_confirmed execution_id ->
    `Assoc [ "status", `String "confirmed"
           ; "execution_id", Ids.Execution_id.to_yojson execution_id ]
  | Recording_unconfirmed { execution_id; reason = Recording_confirmation_unavailable } ->
    `Assoc [ "status", `String "unconfirmed"
           ; "execution_id", Ids.Execution_id.to_yojson execution_id
           ; "reason", `String "recording_confirmation_unavailable" ]

let resolve_managed_agent_call ?mcp_session_id request =
  let requested_name = Mcp_server_eio_call_request.requested_name request in
  let arguments = Mcp_server_eio_call_request.arguments request in
  let identity =
    Client_registry_eio.get_or_create_identity ?mcp_session_id arguments
  in
  match Mcp_server_eio_caller_identity.caller_agent_name_from_arguments arguments with
  | None ->
    (* No door named this call: the session's identity names it. *)
    Agent_core_tool_contract.resolve_requested_tool_call
      ~agent_name:identity.Client_identity.agent_name
      ~requested_name ~arguments
  | Some caller ->
    (* The door wrote the credential's name under the caller marker
       (Mcp_actor_injection). A projection's declared schema does not know
       the marker, so the projection is checked without it. The name fills
       an [Agent_name] argument and goes back on the operation's arguments,
       so the executor names the caller by the credential, not by the
       identity an earlier call left in the session (RFC
       keeper-events-reach-their-readers D7). *)
    Agent_core_tool_contract.resolve_requested_tool_call
      ~agent_name:caller
      ~requested_name
      ~arguments:(Mcp_server_eio_caller_identity.without_caller_marker arguments)
    |> Result.map (fun (operation, translated) ->
      operation, Mcp_actor_injection.name_arguments ~agent_name:caller translated)

(** Handle tools/call JSON-RPC method *)
let handle_call_tool_eio ~execute_tool_eio ~maybe_emit_resource_notifications
    ~broadcast_tools_list_changed ?(wire_result = fun () -> None)
    ?(protocol = Mcp_transport_protocol.Legacy_protocol)
    ~sw ~clock ?(profile = Full) ?mcp_session_id ~bearer ?keeper_caller state id request =
  (* The active workspace is an admission fact for this call.  In particular,
     [masc_start] may publish a new current scope while executing, but the
     initiating call and every post-execution observation remain attributed to
     this source scope. *)
  let workspace_scope : Mcp_server.workspace_scope =
    Mcp_server.workspace_scope state
  in
  let config = workspace_scope.config in
  let make_response = Mcp_transport_protocol.make_response in
  let request_id =
    match Mcp_transport_protocol.request_id_of_yojson id with
    | Ok request_id -> request_id
    | Error error ->
      invalid_arg
        ("handle_call_tool_eio admitted an invalid MCP request id: "
         ^ Mcp_transport_protocol.request_id_error_to_string error)
  in
  let invocation_ref =
    match mcp_session_id with
    | None -> None
    | Some session_id ->
      (match Tool_invocation_ref.external_mcp ~request_id ~session_id with
       | Ok invocation_ref -> Some invocation_ref
       | Error error ->
         invalid_arg
           ("handle_call_tool_eio admitted an invalid MCP invocation scope: "
            ^ Tool_invocation_ref.error_to_string error))
  in
  let requested_name = Mcp_server_eio_call_request.requested_name request in
  let admitted_arguments = Mcp_server_eio_call_request.arguments request in
  let name, arguments =
    match profile with
    | Managed_agent -> (
        match resolve_managed_agent_call ?mcp_session_id request with
        | Ok resolved -> resolved
        | Error msg ->
            raise (Managed_agent_translation_failed msg))
    | Full | Operator_remote | Seat -> requested_name, admitted_arguments
  in
  (* The executor supplies its actual resolved identity before effects. Capture
     the corresponding Keeper entry at that boundary; neither session rebinding
     nor workspace alias changes can reinterpret the receipt afterwards. *)
  let resolved_caller = ref None in
  let on_caller_resolved (caller : Mcp_server_eio_caller_identity.t) =
    let keeper_entry =
      Keeper_registry.all ~base_path:config.base_path ()
      |> List.find_opt (fun (entry : Keeper_registry.registry_entry) ->
        String.equal entry.name caller.agent_name)
    in
    resolved_caller := Some (caller, keeper_entry)
  in
  (* Measure execution time for telemetry *)
  let start_time = Tool_timing.start () in
  let execute () =
    try
      execute_tool_eio
        ~sw
        ~clock
        ~workspace_scope
        ?profile:(Some profile)
        ?mcp_session_id
        ?invocation_ref
        ~bearer
        ?keeper_caller
        ?on_caller_resolved:(Some on_caller_resolved)
        state
        ~name
        ~arguments
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | Workspace.Not_initialized ->
      (* Server bootstrap incomplete — Masc_domain
         System NotInitialized.  [Runtime_failure] (caller
         cannot fix; the operator must initialise MASC). *)
      Tool_result.error
        ~failure_class:Tool_result.Runtime_failure
        ~tool_name:name ~start_time
        (Masc_domain.masc_error_to_string (Masc_domain.System Masc_domain.System_error.NotInitialized))
    | exn when Keeper_registry_types.is_operator_interrupt exn ->
      (* #28810: operator-requested turn interrupt is a typed cancellation,
         not a crash. The guard covers every Eio delivery shape
         (#28868 review). *)
      Log.Mcp.info "tools/call interrupted by operator: %s" name;
      Tool_result.error
        ~failure_class:Tool_result.Operator_cancelled
        ~tool_name:name
        ~start_time
        Keeper_registry_types.operator_interrupt_detail
    | exn ->
      (* Never let a tool exception crash the MCP server. *)
      let err = Printexc.to_string exn in
      let trace = Printexc.get_backtrace () in
      let err_detail = if String.length trace > 0 then err ^ "\n" ^ trace else err in
      (Log.Mcp.error "tools/call crashed: %s" err_detail;
         (* catch-all for unexpected exceptions —
            [Runtime_failure].  Could become more specific via
            [of_exn] once the exception variants are typed; for
            now blanket Runtime preserves operator-visible
            severity (the existing log line stays ERROR). The
            backtrace is server-internal: the log line above keeps
            it for the operator, and the caller gets only the
            exception. *)
         Tool_result.error
           ~failure_class:Tool_result.Runtime_failure
           ~tool_name:name ~start_time
           (Printf.sprintf "Internal error: %s" err))
  in
  let execution_result = execute () in
  let agent_name, keeper_entry = match !resolved_caller with
    | Some (caller, entry) -> caller.agent_name, entry
    | None -> "unknown", None
  in
  let result = retain_runtime_mcp_observation ~keeper_entry ~tool_name:name
      ~arguments ~start_time execution_result in
  let attempts = 1 in
  let success = not (Tool_result.is_failed result)
  and message = Tool_result.message result
  in
  let duration_ms = int_of_float (Tool_timing.elapsed_ms start_time) in
  let request_id_json =
    Mcp_transport_protocol.request_id_to_yojson request_id
  in
  let request_id_trace_fallback = Yojson.Safe.to_string request_id_json in
  let mcp_session_detail = Json_util.string_opt_to_json mcp_session_id in

  let telemetry_session_id =
    match Json_util.get_string_nonempty arguments "session_id" with
    | Some _ as session_id -> session_id
    | None -> nonempty_string_opt mcp_session_id
  in
  let telemetry_operation_id = Json_util.get_string_nonempty arguments "operation_id" in
  let telemetry_worker_run_id = Json_util.get_string_nonempty arguments "worker_run_id" in
  let failure_observation = failure_observation ~duration_ms result in
  let error_detail =
    Option.map (fun (_failure_class, detail) -> detail) failure_observation
  in
  let otel_trace_id = Otel_spans.current_trace_id () in
  (* One mint per execution at this dispatch boundary. The
     tool_calls row, the trajectory row and the [Tool_called] telemetry event
     all carry this value, so a reader of two streams can tell one physical
     call reported twice from two calls. Minted only when a keeper owns the
     call, because that is when a tool_calls row is written. *)
  let execution_id =
    Option.map (fun _ -> Ids.Execution_id.generate ()) keeper_entry
  in
  let valid_board_fact =
    match Board_tool_evidence.of_metadata (Tool_result.metadata result) with
    | None -> false
    | Some evidence ->
      (match Board_tool_evidence.for_tool ~tool_name:name evidence with
       | Ok _ -> true
       | Error _ -> false)
  in
  (* Commit retained roots and Board facts before later audit and telemetry.
     A Board-only recording fault cannot turn an already committed write into
     a failed Tool response. Its exact recording confirmation travels separately. *)
  let board_action_recording = match keeper_entry, execution_id with
   | Some entry, Some execution_id ->
       let confirmation = try
          record_runtime_mcp_keeper_tool_trace
            ~typed_result:result
            ?mcp_session_id
            entry
            ~tool_name:name
            ~arguments
            ~message
            ~disposition:result
            ~execution_id
            ~duration_ms;
          Recording_confirmed execution_id
        with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
          Mcp_server_eio_helpers.log_mcp_exn ~label:"runtime MCP keeper tool trace failed" exn;
          if Tool_result.retained_artifacts result <> [] then raise exn;
          Recording_unconfirmed { execution_id; reason = Recording_confirmation_unavailable }
       in
       if valid_board_fact then Some confirmation else None
   | Some _, None | None, _ -> None
  in
  Audit_log.log_tool_call config
    ~agent_id:agent_name ~tool_name:name ~success ~error_msg:error_detail
    ?trace_id:otel_trace_id ();
  (match failure_observation with
   | None -> ()
   | Some (failure_class, error_detail) ->
    Log.Mcp.emit (Tool_result.log_level_of_failure_class failure_class)
      ~details:
        (`Assoc
          [
            ("event_family", `String "tool_call_failure");
            ( "failure_class",
              `String (Tool_result.tool_failure_class_to_string failure_class) );
            ("tool_name", `String name);
            ("phase", `String "failure");
            ("request_id", request_id_json);
            ("session_id", mcp_session_detail);
            ("outcome", `String "error");
            ("agent_name", `String agent_name);
            ("duration_ms", `Int duration_ms);
            ("attempts", `Int attempts);
            ("error_detail", `String error_detail);
          ])
      (Printf.sprintf "tool call failed: %s — %s" name
         error_detail));

  let source : Tool_registry.call_source =
    match keeper_entry with
    | Some _ -> Agent_internal
    | None -> External_mcp
  in
  (match keeper_entry with
   | Some entry ->
       let base_path = Keeper_registry.Registry_base_path.of_entry entry in
       Keeper_registry.record_tool_use_for_base_path
         ~base_path entry.name ~tool_name:name ~disposition:result;
       Keeper_registry_tool_usage_persistence.mark_dirty_for_base_path ~base_path entry.name
   | None -> ());

  (* #10358: classify failure mode at the dispatch boundary so
     telemetry carries the diagnostic.  Mirrors the vocabulary
     [Tool_assignment_telemetry.emit_completed] uses below; hoisted
     here so [track_tool_called] can fan out a paired
     [Error_occurred] event for the previously-dead ADT variant. *)
  let telemetry_error_kind =
    match failure_observation with
    | Some _ -> Telemetry_eio.error_kind_of_string "tool_failure"
    | None -> None
  in
  let telemetry_failure_class =
    Option.map (fun (failure_class, _detail) -> failure_class) failure_observation
  in
  (* #49485: model-facing schemas carry public names ("Execute", not
     "tool_execute"), but the by_tool counter keys on this name — refused
     keeper-runtime calls used to land in their own public-name rows with
     zero successes. Normalize to the canonical internal name (the telemetry
     SSOT, cf. keeper_tools_agent_core_bundle) so every attempt on the same
     tool counts under one key. Unresolvable names (e.g. masc_* tools on
     the public MCP surface) come back unchanged. *)
  let telemetry_tool_name =
    Keeper_tool_descriptor_resolution.canonical_tool_name name
  in
  (* Track tool call in telemetry (controlled by MASC_TELEMETRY_ENABLED) *)
  let telemetry_enabled = Env_config_core.telemetry_enabled () in
  if telemetry_enabled then
    (match state.Mcp_server.fs with
     | Some fs ->
         (try Telemetry_eio.track_tool_called ~fs config
                ~tool_name:telemetry_tool_name ~agent_id:agent_name ~success
                ~duration_ms
                ~source:(Tool_registry.string_of_source source)
                ?session_id:telemetry_session_id
                ?operation_id:telemetry_operation_id
                ?worker_run_id:telemetry_worker_run_id
                ?execution_id:(Option.map Ids.Execution_id.to_string execution_id)
                ?failure_class:telemetry_failure_class
                ?error_kind:telemetry_error_kind
                ?error_message:error_detail
                ()
          with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
            Mcp_server_eio_helpers.log_mcp_exn ~label:"telemetry tracking failed" exn)
     | None -> ());

  (* Otel_metric_store: record errors for failed tool calls *)
  if not success then
    Otel_metric_store.record_error ~error_type:name ();
  record_mcp_server_operation_duration result ~duration_ms;

  (* Track in-memory call counter for all declared tool names (including hidden). *)
  (* Tool assignment telemetry: Called → Completed causal chain.
     Lookup latest assignment for this agent, emit Called at start
     and Completed after result is known. *)
  let assignment_id_opt =
    Tool_assignment_telemetry.find_latest_assignment_id ~agent_id:agent_name
  in
  let called_assignment_id_opt =
    match assignment_id_opt with
    | Some aid ->
        let args_hash =
          Agent_core_sha256.(digest_string (Yojson.Safe.to_string arguments) |> to_hex)
        in
        Tool_assignment_telemetry.emit_called
          ~agent_id:agent_name
          ~tool_name:name
          ~arguments_hash:args_hash
          ~source:(Tool_registry.string_of_source source)
          ()
    | None -> None
  in
  (match called_assignment_id_opt with
   | Some aid ->
       let error_kind =
         if not success then
           Tool_assignment_telemetry.error_kind_of_string "tool_failure"
         else None
       in
       Tool_assignment_telemetry.emit_completed
         ~assignment_id:aid
         ~tool_name:name
         ~success
         ~duration_ms:(float_of_int duration_ms)
         ?error_kind
         ()
   | None -> ());

  (* Track in-memory call counter for all declared tool names (including hidden). *)
  Tool_registry.record_call_if_known ~source ?assignment_id:called_assignment_id_opt
    ~tool_name:name ~disposition:result ~duration_ms ();

  let activity_payload =
    let tool_args_preview =
      Observability_redact.redact_tool_input ~tool_name:name arguments
    in
    activity_tool_called_payload
      ~tool_name:name
      ~success
      ~duration_ms
      ~source:(Tool_registry.string_of_source source)
      ?error_detail
      ?tool_args_preview
      arguments
  in

  (* Emit activity graph event for tool call — enables real-time dashboard tracking *)
  (try
    (* fire-and-forget: activity graph emission must not change the tool-call result. *)
    ignore (Activity_graph.emit config
      ~actor:(Activity_graph.entity ~kind:"agent" agent_name)
      ~subject:(Activity_graph.entity ~kind:"tool" name)
      ~kind:
        (Activity_event_kind.to_string (Tool_execution External_tool_called))
      ~payload:activity_payload
      ~tags:(if success then ["tool"; "success"] else ["tool"; "failure"])
      ())
  with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
    Mcp_server_eio_helpers.log_mcp_exn ~label:"activity graph emit failed" exn);

  let trace_id =
    match otel_trace_id with
    | Some tid -> tid
    | None -> request_id_trace_fallback
  in
  let status = status_of_result result in
  let envelope =
    `Assoc [
      ("kind", `String "tool_call");
      ("summary", `String (Llm_provider.Utf8_sanitize.sanitize message));
      ("status", `String status);
      ("tool", `String name);
    ]
  in
  (* The projection the official-client MCP bridge answers with, so both MCP
     servers show a client the same items for the same result. *)
  let content_items, is_error =
    Runtime_official_client_tool.mcp_tool_result_content ~success ~content:message
      ~content_blocks:(content_blocks_of_result result)
  in
  let structured_content = structured_content_of_result ~protocol result in
  let meta_fields =
    [
      ("trace_id", `String trace_id);
      ("agent_id", `String agent_name);
      ("tool", `String name);
      ("duration_ms", `Int duration_ms);
      ("attempts", `Int attempts);
      ("timestamp", `String (Masc_domain.now_iso ()));
    ]
    @ (match board_action_recording with
       | None -> []
       | Some confirmation ->
         [ "board_action_recording", board_action_recording_to_yojson confirmation ])
    @ (match Tool_result.failure_class result with
       | Some failure_class ->
         [ ( "failure_class"
           , `String (Tool_result.tool_failure_class_to_string failure_class) ) ]
       | None -> [])
    @
    (* The handler's own typed metadata, the same object the Keeper bridge
       hands a model turn as the tool output's [_meta]. An MCP client that
       continues a paged read gets the page's position here instead of
       parsing the text a model reads. *)
    match Tool_result.metadata result with
    | Some metadata -> [ "metadata", metadata ]
    | None -> []
  in
  (* [CallToolResult] defines [content], [structuredContent], [isError] and
     [_meta] and nothing else, so the envelope and the call trace go under this
     server's own [_meta] key rather than beside them. The envelope is what the
     TUI renders a call as; the rest is timing and failure classification. *)
  let call_meta =
    Mcp_server.(
      meta_field ~key:tool_call_meta_key (("envelope", envelope) :: meta_fields))
  in
  let result_fields =
    [
      ("content", `List content_items);
      ("isError", `Bool is_error);
      ("_meta", `Assoc call_meta);
    ]
    @
    match structured_content with
    | Some value -> [ ("structuredContent", value) ]
    | None -> []
  in
  let result_fields = match wire_result () with
    | None -> result_fields
    | Some result ->
        let fields = match Mcp_protocol.Mcp_types.tool_result_to_yojson result with
          | `Assoc fields -> fields | _ -> [] in
        let fields = match protocol, result.structured_content with
          | Mcp_transport_protocol.Legacy_protocol, Some `Null ->
              List.remove_assoc "structuredContent" fields
          | (Mcp_transport_protocol.Legacy_protocol | Mcp_transport_protocol.Stateless_protocol _), _ ->
              fields in
        let worker_meta = match result._meta with Some (`Assoc fields) -> fields | None | Some _ -> [] in
        ("_meta", `Assoc (call_meta @ List.filter (fun (key, _) -> not (List.mem_assoc key call_meta)
          && not (String.equal key "io.modelcontextprotocol/serverInfo")) worker_meta))
        :: List.remove_assoc "_meta" fields in
  let result = make_response ~id (`Assoc result_fields) in

  maybe_emit_resource_notifications ~success ~tool_name:name;

  (* Log result *)
  let preview =
    String_util.utf8_safe ~max_bytes:83 ~suffix:"..." message |> String_util.to_string
  in
  let preview = String.map (function '\n' -> ' ' | c -> c) preview in
  let outcome = if success then Tool_result.Ok else Tool_result.Error in
  Log.Mcp.emit (Tool_result.log_level_of_tool_call_outcome outcome)
    ~details:
      (`Assoc
        [
          ("event_family", `String "tool_call");
          ("tool_name", `String name);
          ("phase", `String "result");
          ("request_id", request_id_json);
          ("session_id", mcp_session_detail);
          ("agent_name", `String agent_name);
          ("outcome", `String (Tool_result.string_of_tool_call_outcome outcome));
          ("success", `Bool success);
          ("duration_ms", `Int duration_ms);
          ("attempts", `Int attempts);
        ])
    (Printf.sprintf "%s -> %s" name preview);

  result
