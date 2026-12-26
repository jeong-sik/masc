open Alcotest
open Test_runtime_per_keeper_routing_fixture

module J = Yojson.Safe.Util

let test_runtime_inventory_surfaces_declared_model_capabilities () =
  with_runtime_initialized (fun () ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let gpt =
      List.find
        (fun provider ->
           String.equal
             "openai.gpt"
             (provider |> J.member "runtime_id" |> J.to_string))
        providers
    in
    let caps =
      gpt
      |> J.member "declared_spec"
      |> J.member "model"
      |> J.member "capabilities"
    in
    (match caps with
     | `Assoc _ -> ()
     | _ -> Alcotest.fail "declared model capabilities must be an object");
    Alcotest.(check string)
      "declared capability source"
      "runtime.toml"
      (caps |> J.member "source" |> J.to_string);
    Alcotest.(check bool)
      "declared required tool choice"
      true
      (caps |> J.member "supports_required_tool_choice" |> J.to_bool);
    Alcotest.(check bool)
      "declared named tool choice"
      true
      (caps |> J.member "supports_named_tool_choice" |> J.to_bool);
    Alcotest.(check bool)
      "top-level audio input"
      true
      (gpt |> J.member "supports_audio_input" |> J.to_bool);
    Alcotest.(check bool)
      "top-level video input"
      true
      (gpt |> J.member "supports_video_input" |> J.to_bool);
    Alcotest.(check int)
      "top-level max output tokens"
      32000
      (gpt |> J.member "max_output_tokens" |> J.to_int);
    Alcotest.(check bool)
      "top-level required tool choice"
      true
      (gpt |> J.member "supports_required_tool_choice" |> J.to_bool);
    Alcotest.(check bool)
      "top-level named tool choice"
      true
      (gpt |> J.member "supports_named_tool_choice" |> J.to_bool);
    Alcotest.(check bool)
      "top-level parallel tool calls"
      true
      (gpt |> J.member "supports_parallel_tool_calls" |> J.to_bool);
    Alcotest.(check bool)
      "top-level response format json"
      true
      (gpt |> J.member "supports_response_format_json" |> J.to_bool);
    Alcotest.(check bool)
      "top-level structured output"
      true
      (gpt |> J.member "supports_structured_output" |> J.to_bool);
    Alcotest.(check bool)
      "top-level streaming"
      true
      (gpt |> J.member "streaming" |> J.to_bool);
    Alcotest.(check bool)
      "top-level system prompt"
      true
      (gpt |> J.member "supports_system_prompt" |> J.to_bool);
    Alcotest.(check bool)
      "top-level prompt caching"
      true
      (gpt |> J.member "supports_prompt_caching" |> J.to_bool);
    Alcotest.(check bool)
      "top-level top_k"
      true
      (gpt |> J.member "supports_top_k" |> J.to_bool);
    Alcotest.(check bool)
      "top-level min_p"
      true
      (gpt |> J.member "supports_min_p" |> J.to_bool);
    Alcotest.(check bool)
      "top-level seed"
      true
      (gpt |> J.member "supports_seed" |> J.to_bool);
    Alcotest.(check bool)
      "top-level usage tokens"
      true
      (gpt |> J.member "emits_usage_tokens" |> J.to_bool);
    Alcotest.(check bool)
      "declared audio input"
      true
      (caps |> J.member "supports_audio_input" |> J.to_bool);
    Alcotest.(check bool)
      "declared video input"
      true
      (caps |> J.member "supports_video_input" |> J.to_bool);
    Alcotest.(check bool)
      "declared parallel tool calls"
      true
      (caps |> J.member "supports_parallel_tool_calls" |> J.to_bool);
    Alcotest.(check bool)
      "declared system prompt"
      true
      (caps |> J.member "supports_system_prompt" |> J.to_bool))
;;

let seed_of_route route = Runtime_inference.for_runtime ~name:(entry_runtime route)

let test_thinking_on_enables_thinking_and_preserves () =
  with_runtime_thinking (fun () ->
    let seed = seed_of_route "think" in
    Alcotest.(check (option bool))
      "thinking = true emits Some true"
      (Some true)
      seed.Runtime_thinking_seed.thinking_enabled;
    Alcotest.(check (option bool))
      "preserve-thinking true emits Some true"
      (Some true)
      seed.Runtime_thinking_seed.preserve_thinking)
;;

let test_thinking_on_leaves_preserve_unset () =
  with_runtime_thinking (fun () ->
    let seed = seed_of_route "thinkdefault" in
    Alcotest.(check (option bool))
      "AGENT_CORE request-side preserve capability does not auto-enable preserve"
      None
      seed.Runtime_thinking_seed.preserve_thinking)
;;

let test_explicit_preserve_false_overrides_capability_default () =
  with_runtime_thinking (fun () ->
    let seed = seed_of_route "thinkexplicitoff" in
    Alcotest.(check (option bool))
      "explicit preserve-thinking=false remains Some false"
      (Some false)
      seed.Runtime_thinking_seed.preserve_thinking)
;;

let test_thinking_off_forces_off () =
  with_runtime_thinking (fun () ->
    let seed = seed_of_route "nothink" in
    Alcotest.(check (option bool))
      "thinking = false emits Some false"
      (Some false)
      seed.Runtime_thinking_seed.thinking_enabled)
;;

let test_runtime_inventory_surfaces_parameter_policy () =
  with_runtime_thinking (fun () ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let thinkdefault =
      List.find
        (fun provider ->
           String.equal
             (entry_runtime "thinkdefault")
             (provider |> J.member "runtime_id" |> J.to_string))
        providers
    in
    let policy = thinkdefault |> J.member "parameter_policy" in
    Alcotest.(check string)
      "reasoning toggle wire"
      "chat_template_kwargs"
      (policy |> J.member "reasoning_toggle_wire" |> J.to_string);
    Alcotest.(check string)
      "reasoning replay policy"
      "preserve_always"
      (policy |> J.member "reasoning_replay_policy" |> J.to_string);
    let json_string_list field =
      policy |> J.member field |> J.to_list |> List.map J.to_string
    in
    let expected_ignored_sampling_params =
      [ "temperature"; "top_p"; "presence_penalty"; "frequency_penalty" ]
    in
    Alcotest.(check (list string))
      "ignored sampling params surface model-catalog policy"
      expected_ignored_sampling_params
      (json_string_list "ignored_sampling_params");
    Alcotest.(check (list string))
      "always ignored sampling params surface model-catalog policy"
      expected_ignored_sampling_params
      (json_string_list "always_ignored_sampling_params"))
;;

let test_runtime_inventory_surfaces_effective_capabilities () =
  with_runtime_thinking (fun () ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let thinkdefault =
      List.find
        (fun provider ->
           String.equal
             (entry_runtime "thinkdefault")
             (provider |> J.member "runtime_id" |> J.to_string))
        providers
    in
    let caps = thinkdefault |> J.member "effective_capabilities" in
    Alcotest.(check string)
      "effective capability source"
      "agent_core-provider-config-model"
      (caps |> J.member "source" |> J.to_string);
    Alcotest.(check int)
      "effective max output"
      65536
      (caps |> J.member "max_output_tokens" |> J.to_int);
    Alcotest.(check bool)
      "parallel tool calls"
      true
      (caps |> J.member "supports_parallel_tool_calls" |> J.to_bool);
    Alcotest.(check bool)
      "named tool choice"
      true
      (caps |> J.member "supports_named_tool_choice" |> J.to_bool);
    Alcotest.(check string)
      "assistant tool content format"
      "empty-string"
      (caps |> J.member "assistant_tool_content_format" |> J.to_string);
    Alcotest.(check (list string))
      "accepted reasoning efforts"
      [ "low"; "medium"; "high" ]
      (caps
       |> J.member "accepted_reasoning_efforts"
       |> J.to_list
       |> List.map J.to_string);
    Alcotest.(check string)
      "reasoning streaming field"
      "reasoning_content"
      (caps |> J.member "reasoning_streaming_format" |> J.member "field" |> J.to_string);
    Alcotest.(check string)
      "reasoning replay override"
      "preserve-always"
      (caps |> J.member "reasoning_replay_override" |> J.to_string);
    Alcotest.(check string)
      "task"
      "transcription"
      (caps |> J.member "task" |> J.to_string);
    Alcotest.(check bool)
      "audio input"
      true
      (caps |> J.member "supports_audio_input" |> J.to_bool);
    Alcotest.(check bool)
      "video input"
      true
      (caps |> J.member "supports_video_input" |> J.to_bool);
    Alcotest.(check bool)
      "system prompt"
      true
      (caps |> J.member "supports_system_prompt" |> J.to_bool);
    Alcotest.(check bool)
      "top_k"
      true
      (caps |> J.member "supports_top_k" |> J.to_bool);
    Alcotest.(check (list string))
      "ignored sampling parameters"
      [ "temperature"; "top_p"; "presence_penalty"; "frequency_penalty" ]
      (caps
       |> J.member "ignored_sampling_parameters"
       |> J.to_list
       |> List.map J.to_string);
    Alcotest.(check string)
      "effective modality priority"
      "visual-first"
      (caps |> J.member "modality_priority" |> J.to_string))
;;

let test_runtime_inventory_single_sources_vision_and_cli_capabilities () =
  let toml =
    {|
[runtime]
default = "claude"

[providers.claude]
protocol = "messages-http"
endpoint = "https://api.anthropic.com"
credentials = { type = "inline", value = "synthetic-no-network" }

[providers.deepseek]
protocol = "openai-compatible-http"
endpoint = "https://api.deepseek.com/v1"
credentials = { type = "inline", value = "synthetic-no-network" }

[providers.codex]
protocol = "codex-app-server"
command = "/usr/bin/true"

[providers.kimi_acp]
protocol = "acp"
driver = "kimi_code"
command = "/usr/bin/true"
args = ["acp"]

[runtime.orders.claude]
steps = [{ service = "claude", model = "claude-sonnet-5" }]

[runtime.orders.deepseek]
steps = [{ service = "deepseek", model = "deepseek-v4-flash" }]

[runtime.orders.codex]
steps = [{ service = "codex", model = "gpt-5.6" }]

[runtime.orders.kimi]
steps = [{ service = "kimi_code", model = "k3" }]

[runtime.services.codex.models."gpt-5.6"]
max-context = 400000
[runtime.services.codex.models."gpt-5.6".capabilities]
supports-image-input = true

[runtime.services.kimi_code.models.k3]
max-context = 262144
[runtime.services.kimi_code.models.k3.capabilities]
supports-image-input = true
|}
  in
  with_temp_dir "runtime-info-vision-ssot-" (fun dir ->
    let path = Filename.concat dir "runtime.toml" in
    write_file path toml;
    let saved = Runtime_config_commit.For_testing.snapshot () in
    Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved) (fun () ->
      (match Runtime.init_default ~config_path:path with
       | Ok () -> ()
       | Error detail -> Alcotest.fail detail);
      let inv = Server_dashboard_http_runtime_info.runtime_inventory_json () in
      let providers = inv |> J.member "providers" |> J.to_list in
      let find_entry id =
        List.find
          (fun p -> String.equal id (p |> J.member "runtime_id" |> J.to_string))
          providers
      in
      let check_vision_parity id expected =
        let rt = Option.get (Runtime.get_runtime_by_id id) in
        let entry = find_entry id in
        let eff = entry |> J.member "effective_capabilities" in
        Alcotest.(check bool) (id ^ " Runtime_agent.runtime_accepts_image_input")
          expected (Runtime_agent.runtime_accepts_image_input ~runtime:rt);
        Alcotest.(check bool) (id ^ " inventory supports_image_input")
          expected (entry |> J.member "supports_image_input" |> J.to_bool);
        Alcotest.(check bool) (id ^ " effective_capabilities supports_image_input")
          expected (eff |> J.member "supports_image_input" |> J.to_bool)
      in
      check_vision_parity "claude.claude-sonnet-5" true;
      check_vision_parity "deepseek.deepseek-v4-flash" false;
      check_vision_parity "codex.gpt-5.6" true;
      check_vision_parity "kimi_acp.k3" true;
      (* Official clients / ACP expose real capability booleans while unverified stays available=false *)
      List.iter
        (fun id ->
           let entry = find_entry id in
           let eff = entry |> J.member "effective_capabilities" in
           Alcotest.(check bool) (id ^ " tools_support") true
             (entry |> J.member "tools_support" |> J.to_bool);
           Alcotest.(check bool) (id ^ " streaming") true
             (entry |> J.member "streaming" |> J.to_bool);
           Alcotest.(check bool) (id ^ " effective_capabilities supports_tools") true
             (eff |> J.member "supports_tools" |> J.to_bool);
           Alcotest.(check bool) (id ^ " unverified official client keeps available=false") false
             (entry |> J.member "available" |> J.to_bool))
        [ "codex.gpt-5.6"; "kimi_acp.k3" ]))
;;

let test_runtime_inventory_surfaces_request_config () =
  with_runtime_thinking (fun () ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let thinkdefault =
      List.find
        (fun provider ->
           String.equal
             (entry_runtime "thinkdefault")
             (provider |> J.member "runtime_id" |> J.to_string))
        providers
    in
    let request = thinkdefault |> J.member "request_config" in
    Alcotest.(check string)
      "request config source"
      "agent_core-provider-config"
      (request |> J.member "source" |> J.to_string);
    Alcotest.(check string)
      "provider kind"
      "openai_compat"
      (request |> J.member "provider_kind" |> J.to_string);
    Alcotest.(check string)
      "request path"
      "/chat/completions"
      (request |> J.member "request_path" |> J.to_string);
    Alcotest.(check bool)
      "not responses api"
      false
      (request |> J.member "request_path_targets_responses_api" |> J.to_bool);
    Alcotest.(check int)
      "request max context"
      128000
      (request |> J.member "max_context" |> J.to_int);
    Alcotest.(check (float 0.0001))
      "request top_p"
      0.91
      (request |> J.member "top_p" |> J.to_float);
    Alcotest.(check int)
      "request top_k"
      42
      (request |> J.member "top_k" |> J.to_int);
    Alcotest.(check (float 0.0001))
      "request min_p"
      0.07
      (request |> J.member "min_p" |> J.to_float);
    Alcotest.(check string)
      "response format kind"
      "off"
      (request |> J.member "response_format" |> J.member "kind" |> J.to_string);
    Alcotest.(check bool)
      "response format carries no schema"
      false
      (request |> J.member "response_format" |> J.member "has_schema" |> J.to_bool);
    Alcotest.(check bool)
      "no model capabilities override on provider_config"
      false
      (request |> J.member "has_model_capabilities_override" |> J.to_bool);
    (match request with
     | `Assoc fields ->
       List.iter
         (fun secret_key ->
            Alcotest.(check bool)
              ("secret key omitted: " ^ secret_key)
              false
              (List.mem_assoc secret_key fields))
         [ "api_key"; "headers"; "system_prompt"; "previous_response_id" ]
     | _ -> Alcotest.fail "request_config must be an object"))
;;

let test_runtime_inventory_surfaces_declared_spec () =
  with_runtime_thinking (fun () ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let row_of route =
      List.find
        (fun provider ->
           String.equal
             (entry_runtime route)
             (provider |> J.member "runtime_id" |> J.to_string))
        providers
    in
    let thinkdefault = row_of "thinkdefault" in
    let spec = thinkdefault |> J.member "declared_spec" in
    let provider = spec |> J.member "provider" in
    let model = spec |> J.member "model" in
    let binding = spec |> J.member "binding" in
    Alcotest.(check (float 0.0001))
      "snapshot top_p"
      0.91
      (thinkdefault |> J.member "top_p" |> J.to_float);
    Alcotest.(check int)
      "snapshot top_k"
      42
      (thinkdefault |> J.member "top_k" |> J.to_int);
    Alcotest.(check (float 0.0001))
      "snapshot min_p"
      0.07
      (thinkdefault |> J.member "min_p" |> J.to_float);
    Alcotest.(check string)
      "declared spec source"
      "runtime.toml"
      (spec |> J.member "source" |> J.to_string);
    Alcotest.(check string)
      "provider id"
      "ollama_cloud"
      (provider |> J.member "id" |> J.to_string);
    Alcotest.(check string)
      "api format"
      "chat-completions"
      (provider |> J.member "api_format" |> J.to_string);
    Alcotest.(check string)
      "transport"
      "http"
      (provider |> J.member "transport" |> J.to_string);
    Alcotest.(check bool)
      "provider capabilities absent"
      false
      (provider |> J.member "has_capabilities" |> J.to_bool);
    (match provider |> J.member "behavior_capabilities" with
     | `Null -> ()
     | _ -> Alcotest.fail "absent provider capabilities must remain null");
    Alcotest.(check int)
      "custom header count"
      0
      (provider |> J.member "custom_header_count" |> J.to_int);
    Alcotest.(check string)
      "model id"
      (entry_runtime "thinkdefault")
      ("ollama_cloud." ^ (model |> J.member "id" |> J.to_string));
    Alcotest.(check string)
      "model api name"
      "qwen36-35b-a3b-mtp"
      (model |> J.member "api_name" |> J.to_string);
    Alcotest.(check int)
      "the window the order states"
      128000
      (binding |> J.member "max_context" |> J.to_int);
    (let described = row_of "think" |> J.member "declared_spec" |> J.member "model" in
     Alcotest.(check int)
       "declared max context"
       128000
       (described |> J.member "max_context" |> J.to_int);
     Alcotest.(check bool)
       "declared thinking support"
       true
       (described |> J.member "thinking_support" |> J.to_bool));
    Alcotest.(check (float 0.0001))
      "declared top_p"
      0.91
      (model |> J.member "top_p" |> J.to_float);
    Alcotest.(check int)
      "declared top_k"
      42
      (model |> J.member "top_k" |> J.to_int);
    Alcotest.(check (float 0.0001))
      "declared min_p"
      0.07
      (model |> J.member "min_p" |> J.to_float);
    (match model |> J.member "capabilities" with
     | `Null -> ()
     | _ -> Alcotest.fail "absent model capabilities must remain null");
    Alcotest.(check string)
      "binding provider id"
      "ollama_cloud"
      (binding |> J.member "provider_id" |> J.to_string);
    Alcotest.(check string)
      "binding model id"
      (entry_runtime "thinkdefault")
      ("ollama_cloud." ^ (binding |> J.member "model_id" |> J.to_string));
    Alcotest.(check int)
      "binding max concurrency"
      1
      (binding |> J.member "max_concurrent" |> J.to_int);
    Alcotest.(check bool) "declared parallel suppression" true
      (binding |> J.member "disable_parallel_tool_use" |> J.to_bool);
    Alcotest.(check bool) "effective request carries parallel suppression" true
      (thinkdefault |> J.member "request_config"
       |> J.member "disable_parallel_tool_use" |> J.to_bool);
    Alcotest.(check bool) "model still supports parallel calls" true
      (thinkdefault |> J.member "effective_capabilities"
       |> J.member "supports_parallel_tool_calls" |> J.to_bool);
    (match binding |> J.member "keep_alive", binding |> J.member "num_ctx" with
     | `Null, `Null -> ()
     | _ -> Alcotest.fail "unset binding keep_alive/num_ctx must remain null");
    (match provider with
     | `Assoc fields ->
       List.iter
         (fun secret_key ->
            Alcotest.(check bool)
              ("declared provider secret omitted: " ^ secret_key)
              false
              (List.mem_assoc secret_key fields))
         [ "credentials"; "headers"; "endpoint_url" ]
     | _ -> Alcotest.fail "declared_spec provider must be an object"))
;;

let test_thinking_unknown_runtime_defers () =
  with_runtime_thinking (fun () ->
    let seed = Runtime_inference.for_runtime ~name:"bogus.binding" in
    Alcotest.(check (option bool))
      "unknown runtime id emits None (no per-model signal)"
      None
      seed.Runtime_thinking_seed.thinking_enabled)
;;

let suites =
  [ ( "per-model thinking gate"
    , [ Alcotest.test_case
            "thinking=true enables thinking and preserve-thinking"
            `Quick
            test_thinking_on_enables_thinking_and_preserves
      ; Alcotest.test_case
            "request-side preserve capability stays policy-neutral"
            `Quick
            test_thinking_on_leaves_preserve_unset
      ; Alcotest.test_case
            "explicit preserve-thinking=false stays explicit"
            `Quick
            test_explicit_preserve_false_overrides_capability_default
      ; Alcotest.test_case
            "thinking=false forces thinking off (Some false)"
            `Quick
            test_thinking_off_forces_off
      ; Alcotest.test_case
            "runtime inventory surfaces AGENT_CORE parameter policy"
            `Quick
            test_runtime_inventory_surfaces_parameter_policy
      ; Alcotest.test_case
            "runtime inventory surfaces AGENT_CORE effective capabilities"
            `Quick
            test_runtime_inventory_surfaces_effective_capabilities
      ; Alcotest.test_case
            "runtime inventory single-sources vision and CLI/ACP capabilities"
            `Quick
            test_runtime_inventory_single_sources_vision_and_cli_capabilities
      ; Alcotest.test_case
            "runtime inventory surfaces AGENT_CORE request config"
            `Quick
            test_runtime_inventory_surfaces_request_config
      ; Alcotest.test_case
            "runtime inventory surfaces declared spec"
            `Quick
            test_runtime_inventory_surfaces_declared_spec
      ; Alcotest.test_case
            "runtime inventory surfaces declared model capabilities"
            `Quick
            test_runtime_inventory_surfaces_declared_model_capabilities
      ; Alcotest.test_case
            "unknown runtime id defers (None)"
            `Quick
            test_thinking_unknown_runtime_defers
      ] )
  ]
