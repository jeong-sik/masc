open Server_dashboard_runtime_declaration_projection

let runtime_endpoint_url_of_transport = function
  | Runtime_schema.Http url -> Some url
  | Runtime_schema.Cli _ -> None
;;

let runtime_http_transport_is_loopback url =
  Uri.of_string url |> Uri.host |> Host_address.is_loopback_host_opt
;;

(* Closed over the transports a runtime can have. The dashboard label is
   matched on the constructor, so a fourth transport kind needs its own arm
   instead of joining "cloud" in silence. Both mappings are exhaustive. *)
type runtime_transport_kind =
  | Kind_cli
  | Kind_local
  | Kind_http

let runtime_kind_of_transport = function
  | Runtime_schema.Cli _ -> Kind_cli
  | Runtime_schema.Http url when runtime_http_transport_is_loopback url -> Kind_local
  | Runtime_schema.Http _ -> Kind_http
;;

let runtime_kind_to_string = function
  | Kind_cli -> "cli"
  | Kind_local -> "local"
  | Kind_http -> "http"
;;

(* The operator-facing bucket: a non-loopback HTTP endpoint is remote. *)
let runtime_dashboard_kind_of_runtime_kind = function
  | Kind_local -> "local"
  | Kind_cli -> "cli"
  | Kind_http -> "cloud"
;;

let runtime_default_runtime_id () =
  Runtime.get_default_runtime () |> Option.map (fun (rt : Runtime_instance.t) -> rt.id)
;;

let effective_capabilities_json (rt : Runtime_instance.t) =
  let effective_input = Runtime_agent.input_capabilities_of_runtime rt in
  let supports_image_output = Runtime_agent.runtime_supports_image_output ~runtime:rt in
  let official_capability_fields () =
    [ "supports_tools", `Bool (Runtime_tool_support.declares_tools rt)
    ; "supports_native_streaming", `Bool rt.model.streaming
    ; "supports_multimodal_inputs", `Bool effective_input.supports_multimodal_inputs
    ; "supports_image_input", `Bool effective_input.supports_image_input
    ; "supports_image_output", `Bool supports_image_output
    ; "supports_document_input", `Bool effective_input.supports_document_input
    ; "supports_audio_input", `Bool effective_input.supports_audio_input
    ; "supports_video_input", `Bool effective_input.supports_video_input
    ]
  in
  match rt.execution with
  | Runtime_execution.Codex_app_server _ ->
    `Assoc
      ([ "source", `String "unverified"
       ; "execution", `String "codex_app_server"
       ; "verified", `Bool false
       ]
       @ official_capability_fields ())
  | Runtime_execution.Claude_code _ ->
    `Assoc
      ([ "source", `String "unverified"
       ; "execution", `String "claude_code"
       ; "execution_mode", `String "masc_mcp_only"
       ; "verified", `Bool false
       ]
       @ official_capability_fields ())
  | Runtime_execution.Acp config ->
    `Assoc
      ([ "source", `String "unverified"
       ; "execution", `String ("acp_" ^ Runtime_acp_driver.driver_to_string config.driver)
       ; "driver", `String (Runtime_acp_driver.driver_to_string config.driver)
       ; "verified", `Bool false
       ]
       @ official_capability_fields ())
  | Runtime_execution.Agent_core sealed ->
   (match
      Llm_provider.Provider_config.capabilities_for_config_model
        (Runtime_account_access.api_declaration sealed)
    with
  | None -> `Null
  | Some caps ->
    let accepted_reasoning_efforts =
      match caps.accepted_reasoning_efforts with
      | None -> `Null
      | Some efforts ->
        efforts
        |> List.map Llm_provider.Reasoning_effort.to_string
        |> Json_util.json_string_list
    in
    let supported_models =
      match caps.supported_models with
      | None -> `Null
      | Some models -> Json_util.json_string_list models
    in
    `Assoc
      [ "source", `String "agent_core-provider-config-model"
      ; "max_context_tokens", Json_util.int_opt_to_json caps.max_context_tokens
      ; "max_output_tokens", Json_util.int_opt_to_json caps.max_output_tokens
      ; "supports_tools", `Bool caps.supports_tools
      ; "supports_tool_choice", `Bool caps.supports_tool_choice
      ; "supports_required_tool_choice", `Bool caps.supports_required_tool_choice
      ; "supports_named_tool_choice", `Bool caps.supports_named_tool_choice
      ; "supports_parallel_tool_calls", `Bool caps.supports_parallel_tool_calls
      ; ( "assistant_tool_content_format"
        , `String (assistant_tool_content_format_wire caps.assistant_tool_content_format) )
      ; "supports_reasoning", `Bool caps.supports_reasoning
      ; "accepted_reasoning_efforts", accepted_reasoning_efforts
      ; "thinking_control_format", `String (thinking_control_format_wire caps.thinking_control_format)
      ; ( "preserve_thinking_control_format"
        , `String (preserve_thinking_control_format_wire caps.preserve_thinking_control_format)
        )
      ; "reasoning_output_format", `String (reasoning_output_format_wire caps.reasoning_output_format)
      ; "reasoning_streaming_format", reasoning_streaming_format_json caps.reasoning_streaming_format
      ; "reasoning_replay_override", `String (reasoning_replay_override_wire caps.reasoning_replay_override)
      ; "supports_response_format_json", `Bool caps.supports_response_format_json
      ; "supports_structured_output", `Bool caps.supports_structured_output
      ; "supports_multimodal_inputs", `Bool effective_input.supports_multimodal_inputs
      ; "supports_image_input", `Bool effective_input.supports_image_input
      ; "supports_image_output", `Bool supports_image_output
      ; "supports_document_input", `Bool caps.supports_document_input
      ; "supports_audio_input", `Bool caps.supports_audio_input
      ; "supports_video_input", `Bool caps.supports_video_input
      ; "modality_priority", `String (modality_priority_wire caps.modality_priority)
      ; "task", task_json caps.task
      ; "supports_native_streaming", `Bool caps.supports_native_streaming
      ; "supports_system_prompt", `Bool caps.supports_system_prompt
      ; "supports_assistant_prefill", `Bool caps.supports_assistant_prefill
      ; "supports_prompt_caching", `Bool caps.supports_prompt_caching
      ; "supports_top_k", `Bool caps.supports_top_k
      ; "supports_min_p", `Bool caps.supports_min_p
      ; "supports_seed", `Bool caps.supports_seed
      ; ( "ignored_sampling_parameters"
        , caps.ignored_sampling_parameters
          |> List.map Llm_provider.Capabilities.sampling_parameter_to_string
          |> Json_util.json_string_list )
      ; "emits_usage_tokens", `Bool caps.emits_usage_tokens
      ; "supported_models", supported_models
      ])
;;

let runtime_parameter_policy_json (rt : Runtime_instance.t) =
  let module RD = Llm_provider.Reasoning_dialect in
  let sampling_parameter_json_list values =
    values
    |> List.map Llm_provider.Capabilities.sampling_parameter_to_string
    |> Json_util.json_string_list
  in
  match rt.execution with
  | Runtime_execution.Codex_app_server _ ->
    `Assoc
      [ "source", `String "official-client-owned"
      ; "execution", `String "codex_app_server"
      ]
  | Runtime_execution.Claude_code _ ->
    `Assoc
      [ "source", `String "official-client-owned"
      ; "execution", `String "claude_code"
      ; "execution_mode", `String "masc_mcp_only"
      ]
  | Runtime_execution.Acp config ->
    `Assoc
      [ "source", `String "official-client-owned"
      ; "execution", `String ("acp_" ^ Runtime_acp_driver.driver_to_string config.driver)
      ; "driver", `String (Runtime_acp_driver.driver_to_string config.driver)
      ]
  | Runtime_execution.Agent_core sealed ->
    let provider_config = Runtime_account_access.api_declaration sealed in
    let dialect = RD.for_provider_config provider_config in
    let sampling_candidates = RD.sampling_params_ignored_when_thinking dialect in
    let ignored_sampling_params =
      List.filter
        (fun field -> RD.ignores_sampling_param dialect ~enable_thinking:None field)
        sampling_candidates
    in
    let always_ignored_sampling_params =
      List.filter
        (fun field -> RD.ignores_sampling_param dialect ~enable_thinking:(Some false) field)
        sampling_candidates
    in
    `Assoc
    [ "reasoning_toggle_wire", `String (RD.toggle_wire_to_string dialect.toggle_wire)
    ; "reasoning_replay_policy", `String (RD.replay_policy_to_string dialect.replay_policy)
    ; "ignored_sampling_params", sampling_parameter_json_list ignored_sampling_params
    ; ( "always_ignored_sampling_params"
      , sampling_parameter_json_list always_ignored_sampling_params )
    ]
;;

let admission_json (admission : Runtime_admission.t) =
  `Assoc
    [ "scope", `String (Runtime_admission.scope_to_wire admission.scope)
    ; "declared_max", Json_util.int_opt_to_json admission.declared_max
    ; "enforced_for_runtime", `Bool admission.enforced_for_runtime
    ; ( "snapshot"
      , match admission.slots with
        | None -> `Null
        | Some slots ->
          `Assoc
            [ "max_slots", `Int slots.max_slots
            ; "active", `Int slots.active
            ; "available", `Int slots.available
            ; "queue_length", `Int slots.queue_length
            ] )
    ]
;;

let runtime_inventory_entry_json ~default_id (rt : Runtime_instance.t) =
  let runtime_kind = runtime_kind_of_transport rt.provider.transport in
  let is_official_client_runtime =
    match Runtime_execution.checkpoint_owner rt.execution with
    | Runtime_execution.Official_client -> true
    | Runtime_execution.Masc_agent_core -> false
  in
  let runtime_status =
    if is_official_client_runtime then "configured_unverified" else "configured"
  in
  let effective_input = Runtime_agent.input_capabilities_of_runtime rt in
  let models = [ rt.model.api_name ] in
  let capabilities_declared, caps =
    match rt.model.capabilities with
    | Some caps -> true, caps
    | None ->
      ( false
      , Runtime_schema.model_capabilities_default
        (* DET-OK: a model without a capabilities table is exposed below as
           [capabilities_declared=false]; the all-[None] record only keeps this
           read-only dashboard projection total, it is not a policy default. *) )
  in
  `Assoc
    [ "provider", `String rt.id
    ; "runtime_id", `String rt.id
    ; "provider_id", `String rt.provider.id
    ; "provider_display_name", `String rt.provider.display_name
    ; "model_id", `String rt.model.id
    ; "model_api_name", `String rt.model.api_name
    ; "protocol", `String rt.provider.protocol
    ; "usage_read_configured", `Bool (Option.is_some rt.provider.usage_read)
    ; "transport", `String (runtime_transport_string rt.provider.transport)
    ; "kind", `String (runtime_dashboard_kind_of_runtime_kind runtime_kind)
    ; "runtime_kind", `String (runtime_kind_to_string runtime_kind)
    ; "auth_kind", `String (runtime_auth_kind_of_credential rt.provider.credentials)
    ; "status", `String runtime_status
    ; "available", `Bool (not is_official_client_runtime)
    ; "is_default_runtime", `Bool (Option.equal String.equal default_id (Some rt.id))
    ; "max_context", `Int (Runtime_instance.max_context_of_runtime rt)
    ; "tools_support", `Bool (Runtime_tool_support.declares_tools rt)
    ; "thinking_support", Json_util.bool_opt_to_json rt.model.thinking_support
    ; "streaming", `Bool rt.model.streaming
      (* The sampling temperature the step states.
         [`Null] when unset (the runtime keeps the fleet fallback). Read-only
         projection for the dashboard runtime capability card. *)
    ; ( "temperature"
      , match rt.model.temperature with
        | Some t -> `Float t
        | None -> `Null )
    ; "top_p", Json_util.float_opt_to_json rt.model.top_p
    ; "top_k", Json_util.int_opt_to_json rt.model.top_k
    ; "min_p", Json_util.float_opt_to_json rt.model.min_p
      (* Additive capability projection for dashboard runtime snapshot cards.
         [supports_image_input] and [supports_multimodal_inputs] are
         single-sourced from [Runtime_agent.input_capabilities_of_runtime] so
         [effective_capabilities], [runtime_inventory_entry], and
         [runtime_resolved] agree across HTTP, CLI, and ACP runtimes. Raw
         runtime.toml declarations remain in [declared_spec.model.capabilities]. *)
    ; "capabilities_declared", `Bool capabilities_declared
    ; "max_output_tokens", Json_util.int_opt_to_json caps.max_output_tokens
    ; "supports_tool_choice", Json_util.bool_opt_to_json caps.supports_tool_choice
    ; "supports_required_tool_choice", Json_util.bool_opt_to_json caps.supports_required_tool_choice
    ; "supports_named_tool_choice", Json_util.bool_opt_to_json caps.supports_named_tool_choice
    ; "supports_parallel_tool_calls", Json_util.bool_opt_to_json caps.supports_parallel_tool_calls
    ; "supports_multimodal_inputs", `Bool effective_input.supports_multimodal_inputs
    ; "supports_image_input", `Bool effective_input.supports_image_input
    ; "supports_image_output", `Bool (Runtime_agent.runtime_supports_image_output ~runtime:rt)
      ; "supports_document_input", Json_util.bool_opt_to_json caps.supports_document_input
    ; "supports_audio_input", Json_util.bool_opt_to_json caps.supports_audio_input
    ; "supports_video_input", Json_util.bool_opt_to_json caps.supports_video_input
    ; "thinking_control_format", `String (thinking_control_format_wire caps.thinking_control_format)
    ; "anthropic_thinking_control", anthropic_thinking_control_json caps.anthropic_thinking_control
    ; "supports_response_format_json", Json_util.bool_opt_to_json caps.supports_response_format_json
    ; "supports_structured_output", Json_util.bool_opt_to_json caps.supports_structured_output
    ; "supports_system_prompt", Json_util.bool_opt_to_json caps.supports_system_prompt
    ; "supports_assistant_prefill", Json_util.bool_opt_to_json caps.supports_assistant_prefill
    ; "supports_prompt_caching", Json_util.bool_opt_to_json caps.supports_prompt_caching
    ; "supports_top_k", Json_util.bool_opt_to_json caps.supports_top_k
    ; "supports_min_p", Json_util.bool_opt_to_json caps.supports_min_p
    ; "supports_seed", Json_util.bool_opt_to_json caps.supports_seed
    ; "emits_usage_tokens", Json_util.bool_opt_to_json caps.emits_usage_tokens
    ; "effective_capabilities", effective_capabilities_json rt
    ; "parameter_policy", runtime_parameter_policy_json rt
    ; "request_config", runtime_request_config_json rt
    ; ( "provider_admission"
      , Option.fold ~none:`Null ~some:admission_json (Runtime_admission.of_runtime rt) )
    ; ( "verification"
      , if is_official_client_runtime
        then
          `Assoc
            [ "status", `String "unverified"
            ; "measured", `Bool false
            ; "evidence", `Null
            ; "reason", `String "no_successful_runtime_observation"
            ]
        else `Null )
    ; "declared_spec", runtime_declared_spec_json rt
    ; "model_count", `Int (List.length models)
    ; "models", Json_util.json_string_list models
    ; "source", `String runtime_inventory_source
    ; "endpoint_url", Json_util.string_opt_to_json (runtime_endpoint_url_of_transport rt.provider.transport)
    ; "note", `Null
    ]
;;

let runtime_unique_count values =
  values |> List.sort_uniq String.compare |> List.length
;;

let runtime_assignment_status_json ~default_id =
  let assignments =
    Runtime.keeper_assignments ()
    |> List.sort (fun (left, _) (right, _) -> String.compare left right)
  in
  let assignment_count = List.length assignments in
  let assigned_runtime_ids = List.map snd assignments in
  let assigned_runtimes = List.sort_uniq String.compare assigned_runtime_ids in
  let assigned_runtime_count = List.length assigned_runtimes in
  let default_assignment_count =
    match default_id with
    | None -> 0
    | Some default_id ->
      assignments
      |> List.filter (fun (_, runtime_id) -> String.equal runtime_id default_id)
      |> List.length
  in
  let single_runtime_pin = assignment_count > 1 && assigned_runtime_count = 1 in
  let assignments_match_default =
    assignment_count > 0 && default_assignment_count = assignment_count
  in
  let add_if condition warning warnings =
    if condition then warning :: warnings else warnings
  in
  let warnings =
    []
    |> add_if (assignment_count > 0) "explicit_assignments_present"
    |> add_if single_runtime_pin "single_runtime_assignment_pin"
    |> add_if assignments_match_default "assignments_match_default_runtime"
    |> List.rev
  in
  let status_wire, is_degraded =
    if warnings = []
    then "ok", false
    else if single_runtime_pin || assignments_match_default
    then "degraded", true
    else "watch", false
  in
  let blast_radius =
    if assignment_count = 0
    then "default_runtime_only"
    else if single_runtime_pin
    then "single_runtime_assignment_pin"
    else "mixed_runtime_assignments"
  in
  `Assoc
    [ "schema", `String "masc.runtime_assignment_status.v1"
    ; "source", `String runtime_inventory_source
    ; "status", `String status_wire
    ; "degraded", `Bool is_degraded
    ; "operator_action_required", `Bool (warnings <> [])
    ; "blast_radius", `String blast_radius
    ; "assignment_count", `Int assignment_count
    ; "assigned_runtime_count", `Int assigned_runtime_count
    ; "default_assignment_count", `Int default_assignment_count
    ; "default_runtime_id", Json_util.string_opt_to_json default_id
    ; "warnings", Json_util.json_string_list warnings
    ; "assigned_runtimes", Json_util.json_string_list assigned_runtimes
    ; ( "assignments"
      , `List
          (List.map
             (fun (keeper_name, runtime_id) ->
                `Assoc
                  [ "keeper", `String keeper_name
                  ; "runtime_id", `String runtime_id
                  ; ( "matches_default"
                    , `Bool (Option.equal String.equal default_id (Some runtime_id)) )
                  ])
             assignments) )
    ]
;;

let runtime_inventory_json () =
  let runtimes = Runtime.get_runtimes () in
  let default_id = runtime_default_runtime_id () in
  let kind_of_runtime (rt : Runtime_instance.t) =
    runtime_kind_of_transport rt.provider.transport
    |> runtime_dashboard_kind_of_runtime_kind
  in
  let count_models kind =
    runtimes
    |> List.filter (fun rt -> String.equal (kind_of_runtime rt) kind)
    |> List.length
  in
  let provider_ids = List.map (fun (rt : Runtime_instance.t) -> rt.provider.id) runtimes in
  `Assoc
    [ "updated_at", `String (Masc_domain.now_iso ())
    ; "source", `String runtime_inventory_source
    ; "config_path", Json_util.string_opt_to_json (Runtime_config_file.config_path ())
    ; "startup_degradation", Runtime.startup_report_to_yojson ()
    ; ( "summary"
      , `Assoc
          [ "providers", `Int (runtime_unique_count provider_ids)
          ; "runtimes", `Int (List.length runtimes)
          ; "local_models", `Int (count_models "local")
          ; "cloud_models", `Int (count_models "cloud")
          ; "cli_models", `Int (count_models "cli")
          ; "default_runtime_id", Json_util.string_opt_to_json default_id
          ] )
    ; "assignment_status", runtime_assignment_status_json ~default_id
    ; "providers", `List (List.map (runtime_inventory_entry_json ~default_id) runtimes)
    ]
;;
