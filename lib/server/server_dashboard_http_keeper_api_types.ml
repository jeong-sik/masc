(** Server_dashboard_http_keeper_api_types — routing types + shared helpers
    extracted from Server_dashboard_http_keeper_api (3136 LoC godfile).

    See server_dashboard_http_keeper_api_types.mli for rationale. *)

let keeper_api_prefix = "/api/v1/keepers/"
let keeper_suffix_config = "/config"
let keeper_suffix_secrets = "/secrets"
let keeper_suffix_github_identity = "/github-identity"
let keeper_suffix_github_login = "/github-login"
let keeper_suffix_github_token = "/github-token"
let keeper_suffix_oauth_login = "/oauth-login"
let keeper_suffix_identity_refresh = "/identity-refresh"
let keeper_suffix_identity_switch = "/identity-switch"
let keeper_suffix_boot = "/boot"
let keeper_suffix_up = "/up"
let keeper_suffix_shutdown = "/shutdown"
let keeper_suffix_reset = "/reset"
let keeper_suffix_clear = "/clear"
let keeper_suffix_checkpoints = "/checkpoints"
let keeper_suffix_runtime_trace = "/runtime-trace"
let keeper_suffix_directive = "/directive"
let keeper_suffix_paused_work = "/paused-work"
let keeper_suffix_provider_input = "/provider-input"
let keeper_suffix_provider_input_part = "/provider-input/part"
let keeper_suffix_prompt_captures = "/prompt-captures"
let keeper_suffix_prompt_capture = "/prompt-capture"
let keeper_suffix_prompt_diff = "/prompt-diff"
let keeper_suffix_cache_outcome = "/cache-outcome"
let keeper_suffix_working_context = "/working-context"
let keeper_suffix_file_changes = "/file-changes"
let keeper_suffix_operator_note = "/operator-note"

let cache_key_string_segment value =
  Printf.sprintf "s%d:%s" (String.length value) value
;;

let cache_key_string_opt_segment = function
  | Some value -> "some:" ^ cache_key_string_segment value
  | None -> "none"
;;

let cache_key_int_opt_segment = function
  | Some value -> "some:i:" ^ string_of_int value
  | None -> "none"
;;

let keeper_config_cache_key (config : Workspace.config) name =
  Printf.sprintf
    "keeper:config:%s:%s"
    (cache_key_string_segment (Workspace.masc_dir config))
    (cache_key_string_segment name)
;;

let keeper_composite_cache_prefix ~base_path =
  Printf.sprintf "keeper:composite:%s:"
    (cache_key_string_segment (Common.masc_dir_from_base_path ~base_path))
;;

let keeper_composite_cache_key ~base_path name =
  keeper_composite_cache_prefix ~base_path ^ cache_key_string_segment name
;;

let invalidate_workspace_keeper_composites ~base_path =
  Dashboard_cache.invalidate_prefix (keeper_composite_cache_prefix ~base_path)
;;

let invalidate_keeper_composite_cache ~base_path ~name =
  Dashboard_cache.invalidate (keeper_composite_cache_key ~base_path name)
;;

let keeper_runtime_trace_cache_prefix ~base_path ~name =
  Printf.sprintf "keeper:runtime-trace:%s:%s:"
    (cache_key_string_segment (Common.masc_dir_from_base_path ~base_path))
    (cache_key_string_segment name)
;;

let invalidate_keeper_runtime_traces ~base_path ~name =
  Dashboard_cache.invalidate_prefix (keeper_runtime_trace_cache_prefix ~base_path ~name)
;;

let keeper_runtime_trace_cache_key (config : Workspace.config) name ?trace_id
      ?turn_id ~limit ()
  =
  Printf.sprintf
    "%s%s:%s:%d"
    (keeper_runtime_trace_cache_prefix ~base_path:config.base_path ~name)
    (cache_key_string_opt_segment trace_id)
    (cache_key_int_opt_segment turn_id)
    limit
;;

type keeper_post_route_kind =
  | Keeper_post_config
  | Keeper_post_secrets
  | Keeper_post_github_login
  | Keeper_post_github_token
  | Keeper_post_oauth_login
  | Keeper_post_identity_refresh
  | Keeper_post_identity_switch
  | Keeper_post_boot
  | Keeper_post_up
  | Keeper_post_shutdown
  | Keeper_post_reset
  | Keeper_post_clear
  | Keeper_post_checkpoints
  | Keeper_post_directive
  | Keeper_post_paused_work
  | Keeper_post_operator_note
  | Keeper_post_unknown

let classify_keeper_post_route req_path =
  if not (String.starts_with ~prefix:keeper_api_prefix req_path)
  then Keeper_post_unknown
  else
    let plen = String.length keeper_api_prefix in
    let tlen = String.length req_path in
    let ends_with suffix =
      tlen > plen + String.length suffix
      && String.ends_with ~suffix req_path
    in
    if ends_with keeper_suffix_config then Keeper_post_config
    else if ends_with keeper_suffix_secrets then Keeper_post_secrets
    else if ends_with keeper_suffix_github_login then Keeper_post_github_login
    else if ends_with keeper_suffix_github_token then Keeper_post_github_token
    else if ends_with keeper_suffix_oauth_login then Keeper_post_oauth_login
    else if ends_with keeper_suffix_identity_refresh
    then Keeper_post_identity_refresh
    else if ends_with keeper_suffix_identity_switch
    then Keeper_post_identity_switch
    else if ends_with keeper_suffix_boot then Keeper_post_boot
    else if ends_with keeper_suffix_up then Keeper_post_up
    else if ends_with keeper_suffix_shutdown then Keeper_post_shutdown
    else if ends_with keeper_suffix_reset then Keeper_post_reset
    else if ends_with keeper_suffix_clear then Keeper_post_clear
    else if ends_with keeper_suffix_checkpoints then Keeper_post_checkpoints
    else if ends_with keeper_suffix_directive then Keeper_post_directive
    else if ends_with keeper_suffix_operator_note then Keeper_post_operator_note
    else if ends_with keeper_suffix_paused_work then Keeper_post_paused_work
    else Keeper_post_unknown

let keeper_path_ends_with req_path suffix =
  let plen = String.length keeper_api_prefix in
  let tlen = String.length req_path in
  let slen = String.length suffix in
  tlen > plen + slen
  && String.starts_with ~prefix:keeper_api_prefix req_path
  && String.ends_with ~suffix req_path

let is_valid_keeper_name = Keeper_config.validate_name

(* The shape is checked here, not left to the caller: a path where the
   prefix and the suffix overlap, such as [/api/v1/keepers/github-identity],
   has no name segment, and [String.sub] on it would raise. *)
let extract_keeper_name_for_suffix req_path suffix =
  if not (keeper_path_ends_with req_path suffix)
  then ""
  else (
    let plen = String.length keeper_api_prefix in
    let slen = String.length suffix in
    let raw =
      String.trim
        (String.sub req_path plen (String.length req_path - plen - slen))
    in
    if is_valid_keeper_name raw then raw else "")

(* The POST dispatcher's spelling. One grammar, so one body: a second
   definition is a rule that can drift on one side, and a test of the pair can
   only ever agree with itself. *)
let extract_keeper_name_for_post = extract_keeper_name_for_suffix

let trace_identity_matches ?turn_id keeper_name trace_id
    (identity : Keeper_runtime_manifest.row_identity) =
  String.equal identity.keeper_name keeper_name
  && String.equal identity.trace_id trace_id
  && (match turn_id with None -> true | Some wanted -> identity.keeper_turn_id = Some wanted)

let manifest_row_matches ?turn_id keeper_name trace_id (row : Keeper_runtime_manifest.t) =
  trace_identity_matches ?turn_id keeper_name trace_id
    { keeper_name = row.keeper_name; trace_id = row.trace_id; keeper_turn_id = row.keeper_turn_id }

let unique_present_paths paths =
  paths
  |> List.filter_map (fun value ->
       match value with
       | Some path -> String_util.trim_nonempty path
       | _ -> None)
  |> Json_util.dedupe_keep_order

type 'a public_field =
  | Absent
  | Null
  | Present of 'a

type public_degraded_retry =
  { dr_runtime : string public_field
  ; dr_reason : string public_field
  }

type public_receipt_runtime =
  { rt_name : string public_field
  ; rt_attempt_count : int public_field
  ; rt_lane_attempt_count : int public_field
  ; rt_lane_evidence : Keeper_runtime_walk_evidence.t public_field
  ; rt_fallback_applied : bool public_field
  ; rt_outcome : string public_field
  ; rt_agent_core_internal_runtime_allowed : bool public_field
  ; rt_degraded_retry_applied : public_degraded_retry public_field
  ; rt_degraded_retry_deferred : public_degraded_retry public_field
  }

type public_receipt_sandbox =
  { sb_kind : string public_field
  ; sb_sandbox_root : string public_field
  ; sb_network_mode : string public_field
  }

type public_receipt_tool_surface =
  { ts_turn_lane : string public_field }

type public_receipt_error =
  { err_kind : string public_field
  ; err_message : string public_field
  }

type public_receipt_path_resolution =
  { path_read_implicit_cwd : bool public_field
  ; path_read_explicit_cwd_supported : bool public_field
  ; path_read_basis : string public_field
  ; path_discover_before_read : string public_field
  ; path_execute_path_basis : string public_field
  ; path_masc_state_basis : string public_field
  }

type public_receipt_runtime_contract =
  { rc_keeper_name : string public_field
  ; rc_trace_id : string public_field
  ; rc_session_id : string public_field
  ; rc_keeper_turn_id : int public_field
  ; rc_task_id : string public_field
  ; rc_goal_ids : string list public_field
  ; rc_sandbox_profile : string public_field
  ; rc_sandbox_root : string public_field
  ; rc_sandbox_roots : string list public_field
  ; rc_path_resolution : public_receipt_path_resolution public_field
  ; rc_network_mode : string public_field
  ; rc_runtime_profile : string public_field
  }

type public_receipt_action_radius =
  { ar_tool_name : string public_field
  ; ar_action_key : string public_field
  ; ar_target_kind : string public_field
  ; ar_target_path : string public_field
  ; ar_sandbox_target : string public_field
  ; ar_endpoint : string public_field
  ; ar_observed_paths : string list public_field
  ; ar_duration_ms : float public_field
  ; ar_error : string public_field
  }

type public_execution_receipt =
  { pr_schema : string public_field
  ; pr_recorded_at : string public_field
  ; pr_keeper_name : string public_field
  ; pr_trace_id : string public_field
  ; pr_turn_count : int public_field
  ; pr_agent_core_turn_count : int public_field
  ; pr_current_task_id : string public_field
  ; pr_outcome : string public_field
  ; pr_terminal_reason_code : string public_field
  ; pr_operator_disposition : string public_field
  ; pr_operator_disposition_reason : string public_field
  ; pr_runtime_contract : public_receipt_runtime_contract public_field
  ; pr_action_radius : public_receipt_action_radius public_field
  ; pr_response_text_present : bool public_field
  ; pr_completion_contract_result : string public_field
  ; pr_actionable_signal : string public_field
  ; pr_tool_surface : public_receipt_tool_surface public_field
  ; pr_sandbox : public_receipt_sandbox public_field
  ; pr_runtime : public_receipt_runtime public_field
  ; pr_stop_reason : string public_field
  ; pr_error : public_receipt_error public_field
  ; pr_started_at : string public_field
  ; pr_ended_at : string public_field
  ; pr_extra_system_context_digest : string public_field
  ; pr_extra_system_context_injected_size : int public_field
  ; pr_extra_system_context_computed_size : int public_field
  }

(* A value of another shape is left out like a missing one, so the log is what
   tells a changed writer from a field that was never written. Only the key is
   named: the value was not checked. *)
let decode_field decode key fields =
  match List.assoc_opt key fields with
  | None -> Absent
  | Some `Null -> Null
  | Some value ->
    (match decode value with
     | Some decoded -> Present decoded
     | None ->
       Log.Keeper.warn
         "execution receipt field %s has an unexpected shape and is left out of the runtime trace"
         key;
       Absent)

let decode_string = function
  | `String value -> Some value
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ -> None

let decode_int = function
  | `Int value -> Some value
  | `Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _ -> None

let decode_bool = function
  | `Bool value -> Some value
  | `Null | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _ -> None

let decode_float = function
  | `Float value -> Some value
  | `Int value -> Some (float_of_int value)
  | `Null | `Bool _ | `Intlit _ | `String _ | `List _ | `Assoc _ -> None

let decode_string_list = function
  | `List items ->
    let rec collect acc = function
      | [] -> Some (List.rev acc)
      | `String item :: rest -> collect (item :: acc) rest
      | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) :: _ ->
        None
    in
    collect [] items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> None

let decode_degraded_retry = function
  | `Assoc fields ->
    Some
      { dr_runtime = decode_field decode_string "runtime" fields
      ; dr_reason = decode_field decode_string "reason" fields
      }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let decode_lane_evidence json =
  match Keeper_runtime_walk_evidence.of_yojson json with
  | Ok evidence -> Some evidence
  | Error _ -> None

let decode_receipt_runtime = function
  | `Assoc fields ->
    Some
      { rt_name = decode_field decode_string "name" fields
      ; rt_attempt_count = decode_field decode_int "attempt_count" fields
      ; rt_lane_attempt_count = decode_field decode_int "lane_attempt_count" fields
      ; rt_lane_evidence = decode_field decode_lane_evidence "lane_evidence" fields
      ; rt_fallback_applied = decode_field decode_bool "fallback_applied" fields
      ; rt_outcome = decode_field decode_string "outcome" fields
      ; rt_agent_core_internal_runtime_allowed =
          decode_field decode_bool "agent_core_internal_runtime_allowed" fields
      ; rt_degraded_retry_applied =
          decode_field decode_degraded_retry "degraded_retry_applied" fields
      ; rt_degraded_retry_deferred =
          decode_field decode_degraded_retry "degraded_retry_deferred" fields
      }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let decode_receipt_sandbox = function
  | `Assoc fields ->
    Some
      { sb_kind = decode_field decode_string "kind" fields
      ; sb_sandbox_root = decode_field decode_string "sandbox_root" fields
      ; sb_network_mode = decode_field decode_string "network_mode" fields
      }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let decode_receipt_tool_surface = function
  | `Assoc fields ->
    Some { ts_turn_lane = decode_field decode_string "turn_lane" fields }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let decode_receipt_error = function
  | `Assoc fields ->
    Some
      { err_kind = decode_field decode_string "kind" fields
      ; err_message = decode_field decode_string "message" fields
      }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let decode_receipt_path_resolution = function
  | `Assoc fields ->
    Some
      { path_read_implicit_cwd = decode_field decode_bool "read_implicit_cwd" fields
      ; path_read_explicit_cwd_supported =
          decode_field decode_bool "read_explicit_cwd_supported" fields
      ; path_read_basis = decode_field decode_string "read_basis" fields
      ; path_discover_before_read =
          decode_field decode_string "discover_before_read" fields
      ; path_execute_path_basis =
          decode_field decode_string "execute_path_basis" fields
      ; path_masc_state_basis = decode_field decode_string "masc_state_basis" fields
      }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let decode_receipt_runtime_contract = function
  | `Assoc fields ->
    Some
      { rc_keeper_name = decode_field decode_string "keeper_name" fields
      ; rc_trace_id = decode_field decode_string "trace_id" fields
      ; rc_session_id = decode_field decode_string "session_id" fields
      ; rc_keeper_turn_id = decode_field decode_int "keeper_turn_id" fields
      ; rc_task_id = decode_field decode_string "task_id" fields
      ; rc_goal_ids = decode_field decode_string_list "goal_ids" fields
      ; rc_sandbox_profile = decode_field decode_string "sandbox_profile" fields
      ; rc_sandbox_root = decode_field decode_string "sandbox_root" fields
      ; rc_sandbox_roots = decode_field decode_string_list "sandbox_roots" fields
      ; rc_path_resolution =
          decode_field decode_receipt_path_resolution "path_resolution" fields
      ; rc_network_mode = decode_field decode_string "network_mode" fields
      ; rc_runtime_profile = decode_field decode_string "runtime_profile" fields
      }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let decode_receipt_action_radius = function
  | `Assoc fields ->
    Some
      { ar_tool_name = decode_field decode_string "tool_name" fields
      ; ar_action_key = decode_field decode_string "action_key" fields
      ; ar_target_kind = decode_field decode_string "target_kind" fields
      ; ar_target_path = decode_field decode_string "target_path" fields
      ; ar_sandbox_target = decode_field decode_string "sandbox_target" fields
      ; ar_endpoint = decode_field decode_string "endpoint" fields
      ; ar_observed_paths = decode_field decode_string_list "observed_paths" fields
      ; ar_duration_ms = decode_field decode_float "duration_ms" fields
      ; ar_error = decode_field decode_string "error" fields
      }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let execution_receipt_public_of_json = function
  | `Assoc fields ->
    Some
      { pr_schema = decode_field decode_string "schema" fields
      ; pr_recorded_at = decode_field decode_string "recorded_at" fields
      ; pr_keeper_name = decode_field decode_string "keeper_name" fields
      ; pr_trace_id = decode_field decode_string "trace_id" fields
      ; pr_turn_count = decode_field decode_int "turn_count" fields
      ; pr_agent_core_turn_count = decode_field decode_int "agent_core_turn_count" fields
      ; pr_current_task_id = decode_field decode_string "current_task_id" fields
      ; pr_outcome = decode_field decode_string "outcome" fields
      ; pr_terminal_reason_code =
          decode_field decode_string "terminal_reason_code" fields
      ; pr_operator_disposition =
          decode_field decode_string "operator_disposition" fields
      ; pr_operator_disposition_reason =
          decode_field decode_string "operator_disposition_reason" fields
      ; pr_runtime_contract =
          decode_field decode_receipt_runtime_contract "runtime_contract" fields
      ; pr_action_radius =
          decode_field decode_receipt_action_radius "action_radius" fields
      ; pr_response_text_present =
          decode_field decode_bool "response_text_present" fields
      ; pr_completion_contract_result =
          decode_field decode_string "completion_contract_result" fields
      ; pr_actionable_signal = decode_field decode_string "actionable_signal" fields
      ; pr_tool_surface =
          decode_field decode_receipt_tool_surface "tool_surface" fields
      ; pr_sandbox = decode_field decode_receipt_sandbox "sandbox" fields
      ; pr_runtime = decode_field decode_receipt_runtime "runtime" fields
      ; pr_stop_reason = decode_field decode_string "stop_reason" fields
      ; pr_error = decode_field decode_receipt_error "error" fields
      ; pr_started_at = decode_field decode_string "started_at" fields
      ; pr_ended_at = decode_field decode_string "ended_at" fields
      ; pr_extra_system_context_digest =
          decode_field decode_string "extra_system_context_digest" fields
      ; pr_extra_system_context_injected_size =
          decode_field decode_int "extra_system_context_injected_size" fields
      ; pr_extra_system_context_computed_size =
          decode_field decode_int "extra_system_context_computed_size" fields
      }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let encode_field encode key = function
  | Absent -> None
  | Null -> Some (key, `Null)
  | Present value -> Some (key, encode value)

let encode_string value = `String value
let encode_int value = `Int value
let encode_bool value = `Bool value
let encode_float value = `Float value
let encode_string_list values = `List (List.map encode_string values)

let assoc_of_fields items =
  `Assoc (List.filter_map (fun item -> item) items)

(* The evidence codec records which provider and model a failure named. The
   trace leaves those two fields out, at any depth, as it does
   [runtime.selected_model]. *)
let encode_lane_evidence evidence =
  let rec without_identity = function
    | `Assoc fields ->
      `Assoc
        (List.filter_map
           (function
             | ("provider" | "model"), _ -> None
             | key, value -> Some (key, without_identity value))
           fields)
    | `List values -> `List (List.map without_identity values)
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _) as value -> value
  in
  without_identity (Keeper_runtime_walk_evidence.to_yojson evidence)

let encode_degraded_retry (value : public_degraded_retry) =
  assoc_of_fields
    [ encode_field encode_string "runtime" value.dr_runtime
    ; encode_field encode_string "reason" value.dr_reason
    ]

let encode_receipt_runtime (value : public_receipt_runtime) =
  assoc_of_fields
    [ encode_field encode_string "name" value.rt_name
    ; encode_field encode_int "attempt_count" value.rt_attempt_count
    ; encode_field encode_int "lane_attempt_count" value.rt_lane_attempt_count
    ; encode_field encode_lane_evidence "lane_evidence" value.rt_lane_evidence
    ; encode_field encode_bool "fallback_applied" value.rt_fallback_applied
    ; encode_field encode_string "outcome" value.rt_outcome
    ; encode_field encode_bool "agent_core_internal_runtime_allowed"
        value.rt_agent_core_internal_runtime_allowed
    ; encode_field encode_degraded_retry "degraded_retry_applied"
        value.rt_degraded_retry_applied
    ; encode_field encode_degraded_retry "degraded_retry_deferred"
        value.rt_degraded_retry_deferred
    ]

let encode_receipt_sandbox (value : public_receipt_sandbox) =
  assoc_of_fields
    [ encode_field encode_string "kind" value.sb_kind
    ; encode_field encode_string "sandbox_root" value.sb_sandbox_root
    ; encode_field encode_string "network_mode" value.sb_network_mode
    ]

let encode_receipt_tool_surface (value : public_receipt_tool_surface) =
  assoc_of_fields
    [ encode_field encode_string "turn_lane" value.ts_turn_lane ]

let encode_receipt_error (value : public_receipt_error) =
  assoc_of_fields
    [ encode_field encode_string "kind" value.err_kind
    ; encode_field encode_string "message" value.err_message
    ]

let encode_receipt_path_resolution (value : public_receipt_path_resolution) =
  assoc_of_fields
    [ encode_field encode_bool "read_implicit_cwd" value.path_read_implicit_cwd
    ; encode_field encode_bool "read_explicit_cwd_supported"
        value.path_read_explicit_cwd_supported
    ; encode_field encode_string "read_basis" value.path_read_basis
    ; encode_field encode_string "discover_before_read"
        value.path_discover_before_read
    ; encode_field encode_string "execute_path_basis" value.path_execute_path_basis
    ; encode_field encode_string "masc_state_basis" value.path_masc_state_basis
    ]

let encode_receipt_runtime_contract (value : public_receipt_runtime_contract) =
  assoc_of_fields
    [ encode_field encode_string "keeper_name" value.rc_keeper_name
    ; encode_field encode_string "trace_id" value.rc_trace_id
    ; encode_field encode_string "session_id" value.rc_session_id
    ; encode_field encode_int "keeper_turn_id" value.rc_keeper_turn_id
    ; encode_field encode_string "task_id" value.rc_task_id
    ; encode_field encode_string_list "goal_ids" value.rc_goal_ids
    ; encode_field encode_string "sandbox_profile" value.rc_sandbox_profile
    ; encode_field encode_string "sandbox_root" value.rc_sandbox_root
    ; encode_field encode_string_list "sandbox_roots" value.rc_sandbox_roots
    ; encode_field encode_receipt_path_resolution "path_resolution"
        value.rc_path_resolution
    ; encode_field encode_string "network_mode" value.rc_network_mode
    ; encode_field encode_string "runtime_profile" value.rc_runtime_profile
    ]

let encode_receipt_action_radius (value : public_receipt_action_radius) =
  assoc_of_fields
    [ encode_field encode_string "tool_name" value.ar_tool_name
    ; encode_field encode_string "action_key" value.ar_action_key
    ; encode_field encode_string "target_kind" value.ar_target_kind
    ; encode_field encode_string "target_path" value.ar_target_path
    ; encode_field encode_string "sandbox_target" value.ar_sandbox_target
    ; encode_field encode_string "endpoint" value.ar_endpoint
    ; encode_field encode_string_list "observed_paths" value.ar_observed_paths
    ; encode_field encode_float "duration_ms" value.ar_duration_ms
    ; encode_field encode_string "error" value.ar_error
    ]

let execution_receipt_public_to_json (value : public_execution_receipt) =
  assoc_of_fields
    [ encode_field encode_string "schema" value.pr_schema
    ; encode_field encode_string "recorded_at" value.pr_recorded_at
    ; encode_field encode_string "keeper_name" value.pr_keeper_name
    ; encode_field encode_string "trace_id" value.pr_trace_id
    ; encode_field encode_int "turn_count" value.pr_turn_count
    ; encode_field encode_int "agent_core_turn_count" value.pr_agent_core_turn_count
    ; encode_field encode_string "current_task_id" value.pr_current_task_id
    ; encode_field encode_string "outcome" value.pr_outcome
    ; encode_field encode_string "terminal_reason_code"
        value.pr_terminal_reason_code
    ; encode_field encode_string "operator_disposition"
        value.pr_operator_disposition
    ; encode_field encode_string "operator_disposition_reason"
        value.pr_operator_disposition_reason
    ; encode_field encode_receipt_runtime_contract "runtime_contract"
        value.pr_runtime_contract
    ; encode_field encode_receipt_action_radius "action_radius"
        value.pr_action_radius
    ; encode_field encode_bool "response_text_present"
        value.pr_response_text_present
    ; encode_field encode_string "completion_contract_result"
        value.pr_completion_contract_result
    ; encode_field encode_string "actionable_signal" value.pr_actionable_signal
    ; encode_field encode_receipt_tool_surface "tool_surface" value.pr_tool_surface
    ; encode_field encode_receipt_sandbox "sandbox" value.pr_sandbox
    ; encode_field encode_receipt_runtime "runtime" value.pr_runtime
    ; encode_field encode_string "stop_reason" value.pr_stop_reason
    ; encode_field encode_receipt_error "error" value.pr_error
    ; encode_field encode_string "started_at" value.pr_started_at
    ; encode_field encode_string "ended_at" value.pr_ended_at
    ; encode_field encode_string "extra_system_context_digest"
        value.pr_extra_system_context_digest
    ; encode_field encode_int "extra_system_context_injected_size"
        value.pr_extra_system_context_injected_size
    ; encode_field encode_int "extra_system_context_computed_size"
        value.pr_extra_system_context_computed_size
    ]

let first_string_opt values =
  List.find_map (fun value -> value) values

let runtime_manifest_public_json row =
  Keeper_runtime_manifest.public_to_json row

let error_json ?ok message =
  let fields = [ (Refusal_sentence.field, `String message) ] in
  let fields =
    match ok with
    | None -> fields
    | Some value -> ("ok", `Bool value) :: fields
  in
  `Assoc fields

let respond_error ?(status = `Bad_request) ?request ?ok reqd message =
  Http_server_eio.Response.json_value ?request ~status
    (error_json ?ok message) reqd
