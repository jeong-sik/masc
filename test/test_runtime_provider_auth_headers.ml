open Alcotest
open Masc

let provider_config_for_binding config binding =
  Runtime_adapter.materialize_provider_binding
    ~construction:(Runtime_adapter.create_construction ()) config binding
  |> Result.map (fun (selected : Runtime_adapter.provider_materialization) -> selected.provider_config)
;;

let execution_for_binding config binding =
  Runtime_adapter.materialize_execution
    ~construction:(Runtime_adapter.create_construction ()) config binding
  |> Result.map (fun (selected : Runtime_adapter.execution_materialization) -> selected.execution)
;;

(* The model called by the only binding of the settings. *)
let only_model (config : Runtime_schema.config) =
  match List.map (Runtime_schema.model_of_binding config) config.bindings with
  | [ Some model ] -> model
  | models -> failf "expected one binding and its model, got %d" (List.length models)
;;

(* The end of a step: what it asks for besides its service and its model. *)
let and_also = function
  | "" -> ""
  | values -> ", " ^ values
;;

let header_count name headers =
  headers
  |> List.filter (fun (k, _) -> String.equal k name)
  |> List.length

let normalized_header_count name headers =
  let name = String.lowercase_ascii name in
  headers
  |> List.filter (fun (k, _) -> String.equal name (String.lowercase_ascii k))
  |> List.length

let normalized_header_value name headers =
  let name = String.lowercase_ascii name in
  headers
  |> List.find_map (fun (k, v) ->
    if String.equal name (String.lowercase_ascii k) then Some v else None)

let with_env key value f =
  let previous = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some previous -> Unix.putenv key previous
      | None -> Unix.putenv key "")
    f

let runpod_provider =
  { Runtime_schema.id = "runpod_mtp"
  ; enabled = true
  ; display_name = "RunPod"
  ; protocol = "openai-compatible-http"
  ; api_format = Chat_completions_api
  ; request_path = None
  ; wire_kind = None
  ; catalog_provider = None
  ; max_context = None
  ; transport = Http "https://example-runpod.proxy.runpod.net/v1"
  ; credentials = Some (Inline "rp-test-token")
  ; capabilities = None
  ; healthcheck = None
  ; headers = None
  ; connect_timeout_s = None
  ; exact_body_timeout_s = None
  ; admission_account = None
  ; shared_dispatch = None
  ; admission_priority_run_limit = None
  ; max_concurrent = None
  ; acp = None
  ; account_home = None
  ; usage_read = None
  ; store = None
  ; truncation = None
  ; explicit_context_cache_ttl_s = None
  }

let qwen_model =
  { Runtime_schema.id = "qwen"
  ; table_id = "qwen"
  ; api_name = "qwen"
  ; tools_support = true
  ; max_context = Some 160000
  ; thinking_support = Some true
  ; preserve_thinking = Some false
  ; streaming = true
  ; temperature = None
  ; top_p = None
  ; top_k = None
  ; min_p = None
  ; thinking_control = As_supported
  ; reasoning_effort = None
  ; explicit_context_cache_ttl_s = None
  ; capabilities = None
  ; context_rollover_threshold = None
  ; tail_window_messages = None
  ; compaction_keep_ratio = None
  ; agent_compaction_threshold = None
  }

let runpod_binding =
  { Runtime_schema.provider_id = "runpod_mtp"
  ; model_id = "qwen"
  ; table_key = Some "qwen"
  ; enabled = true
  ; is_default = true
  ; wizard_default = false
  ; antigravity_quota_pool = None
  ; max_context = None
  ; max_concurrent = None
  ; disable_parallel_tool_use = false
  ; cache_retention = None
  ; provider_only = []
  ; provider_ignore = []
  ; max_tokens = None
  ; price_input = None
  ; price_output = None
  ; keep_alive = None
  ; num_ctx = None
  ; repeat_penalty = None
  ; repeat_last_n = None
  ; return_progress = None
  ; effort = None
  ; spec = None
  }

let runtime_toml_with_credentials ?(provider_extra = "") ?(step_extra = "") credentials =
  Printf.sprintf
    {|
[runtime]
default = "main"

[providers.runpod_mtp]
display-name = "RunPod"
protocol = "openai-compatible-http"
endpoint = "https://example-runpod.proxy.runpod.net/v1"
max-concurrent = 4

%s

%s

[runtime.orders.main]
steps = [{ service = "runpod_mtp", model = "qwen"%s }]

[runtime.services.runpod_mtp.models.qwen]
max-context = 160000
tools-support = true
capabilities = { supports-top-k = true, supports-min-p = true }
|}
    provider_extra
    credentials
    (and_also step_extra)

let check_parse_error errors expected_path expected_message =
  let matches =
    List.exists
      (fun (err : Runtime_toml.parse_error) ->
         String.equal err.path expected_path
         && String.equal err.message expected_message)
      errors
  in
  check bool "expected parse error" true matches

let check_parse_error_contains errors expected_path expected_message_fragment =
  let matches =
    List.exists
      (fun (err : Runtime_toml.parse_error) ->
         String.equal err.path expected_path
         && String_util.contains_substring err.message expected_message_fragment)
      errors
  in
  check bool "expected parse error" true matches

let inline_credentials =
  {|
[providers.runpod_mtp.credentials]
type = "inline"
value = "rp-test-token"
|}

let test_runtime_toml_rejects_blank_env_credential_key () =
  let content =
    runtime_toml_with_credentials
      {|
[providers.runpod_mtp.credentials]
type = "env"
key = ""
|}
  in
  match Runtime_toml.parse_string content with
  | Ok _ -> fail "expected runtime TOML credential parse error"
  | Error errors ->
    check_parse_error
      errors
      "providers.runpod_mtp.credentials.key"
      "credential type 'env' requires non-empty 'key'"

let test_runtime_toml_threads_provider_connect_timeout () =
  let content =
    runtime_toml_with_credentials
      ~provider_extra:(Runtime_schema.connect_timeout_s_key ^ " = 123.5")
      inline_credentials
  in
  match Runtime_toml.parse_string content with
  | Error errors ->
    failf
      "expected runtime TOML connect-timeout-s to parse: %s"
      (String.concat
         "; "
         (List.map
            (fun (err : Runtime_toml.parse_error) ->
               Printf.sprintf "%s: %s" err.path err.message)
            errors))
  | Ok cfg ->
    (match cfg.providers, cfg.bindings with
     | [ provider ], [ binding ] ->
       check (option (float 0.0)) "provider connect timeout" (Some 123.5)
         provider.Runtime_schema.connect_timeout_s;
       (match provider_config_for_binding cfg binding with
        | Error msg -> failf "unexpected adapter error: %s" msg
        | Ok provider_cfg ->
          check (option (float 0.0)) "provider config connect timeout"
            (Some 123.5) provider_cfg.connect_timeout_s)
     | providers, bindings ->
       failf "expected one provider/binding, got %d/%d"
         (List.length providers)
         (List.length bindings))

(* A declared credential header must not survive into Provider_config.headers:
   auth travels as [api_key] and AGENT_CORE merges it at request time, so a copy here
   duplicates the secret. The strip used to know only authorization and
   x-api-key, while the dashboard's separate list also knew api-key and
   x-auth-token — so the dashboard hid exactly the header the adapter kept
   forwarding. *)
let test_declared_credential_headers_never_reach_provider_config () =
  let content =
    runtime_toml_with_credentials
      ~provider_extra:
        {|[providers.runpod_mtp.headers]
"api-key" = "sk-declared-secret"
"x-auth-token" = "tok-declared-secret"
"x-trace-hint" = "keep-me"
|}
      inline_credentials
  in
  match Runtime_toml.parse_string content with
  | Error errors ->
    failf
      "expected runtime TOML provider headers to parse: %s"
      (String.concat "; "
         (List.map
            (fun (err : Runtime_toml.parse_error) ->
               Printf.sprintf "%s: %s" err.path err.message)
            errors))
  | Ok cfg ->
    (match cfg.bindings with
     | [ binding ] ->
       (match provider_config_for_binding cfg binding with
        | Error msg -> failf "unexpected adapter error: %s" msg
        | Ok provider_cfg ->
          let keys =
            List.map
              (fun (key, _) -> String.lowercase_ascii (String.trim key))
              provider_cfg.headers
          in
          List.iter
            (fun secret_key ->
               check bool
                 (Printf.sprintf "%s is stripped from provider config" secret_key)
                 false
                 (List.exists (String.equal secret_key) keys))
            [ "api-key"; "x-auth-token" ];
          check bool "a non-credential header survives" true
            (List.exists (String.equal "x-trace-hint") keys))
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

let test_runtime_toml_threads_model_sampling_config () =
  let content =
    runtime_toml_with_credentials
      ~step_extra:"top-p = 0.91, top-k = 42, min-p = 0.07"
      inline_credentials
  in
  match Runtime_toml.parse_string content with
  | Error errors ->
    failf
      "expected runtime TOML model sampling config to parse: %s"
      (String.concat
         "; "
         (List.map
            (fun (err : Runtime_toml.parse_error) ->
               Printf.sprintf "%s: %s" err.path err.message)
            errors))
  | Ok cfg ->
    (match cfg.bindings with
     | [ binding ] ->
       let model = only_model cfg in
       check (option (float 0.0001)) "model top_p" (Some 0.91)
         model.Runtime_schema.top_p;
       check (option int) "model top_k" (Some 42) model.Runtime_schema.top_k;
       check (option (float 0.0001)) "model min_p" (Some 0.07)
         model.Runtime_schema.min_p;
       (match provider_config_for_binding cfg binding with
        | Error msg -> failf "unexpected adapter error: %s" msg
        | Ok provider_cfg ->
          check (option (float 0.0001)) "provider config top_p" (Some 0.91)
            provider_cfg.top_p;
          check (option int) "provider config top_k" (Some 42)
            provider_cfg.top_k;
          check (option (float 0.0001)) "provider config min_p" (Some 0.07)
            provider_cfg.min_p)
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

let test_runtime_toml_rejects_non_positive_provider_connect_timeout () =
  let content =
    runtime_toml_with_credentials
      ~provider_extra:(Runtime_schema.connect_timeout_s_key ^ " = 0.0")
      inline_credentials
  in
  match Runtime_toml.parse_string content with
  | Ok _ -> fail "expected runtime TOML connect-timeout-s parse error"
  | Error errors ->
    check_parse_error_contains
      errors
      "providers.runpod_mtp.connect-timeout-s"
      "positive finite float"

let test_runtime_toml_rejects_wrong_typed_provider_connect_timeout () =
  let content =
    runtime_toml_with_credentials
      ~provider_extra:(Runtime_schema.connect_timeout_s_key ^ " = \"600\"")
      inline_credentials
  in
  match Runtime_toml.parse_string content with
  | Ok _ -> fail "expected runtime TOML connect-timeout-s type error"
  | Error errors ->
    check_parse_error_contains
      errors
      "providers.runpod_mtp.connect-timeout-s"
      (Runtime_schema.connect_timeout_s_key ^ " must be a float")

let test_runtime_toml_rejects_invalid_exact_body_timeout () =
  let key = Runtime_schema.exact_body_timeout_s_key in
  List.iter
    (fun raw ->
       let content =
         runtime_toml_with_credentials
           ~provider_extra:(key ^ " = " ^ raw)
           inline_credentials
       in
       match Runtime_toml.parse_string content with
       | Ok _ -> failf "expected %s = %s to be rejected" key raw
       | Error errors ->
         check_parse_error_contains
           errors
           ("providers.runpod_mtp." ^ key)
           "positive finite float")
    [ "0.0"; "-1.0"; "nan"; "inf" ]

let test_runtime_toml_rejects_wrong_typed_exact_body_timeout () =
  let key = Runtime_schema.exact_body_timeout_s_key in
  List.iter
    (fun raw ->
       let content =
         runtime_toml_with_credentials
           ~provider_extra:(key ^ " = " ^ raw)
           inline_credentials
       in
       match Runtime_toml.parse_string content with
       | Ok _ -> failf "expected %s = %s to be rejected" key raw
       | Error errors ->
         check_parse_error errors ("providers.runpod_mtp." ^ key) (key ^ " must be a float"))
    [ "30"; "\"30\"" ]

let test_runtime_toml_rejects_missing_env_credential_key () =
  let content =
    runtime_toml_with_credentials
      {|
[providers.runpod_mtp.credentials]
type = "env"
|}
  in
  match Runtime_toml.parse_string content with
  | Ok _ -> fail "expected runtime TOML credential parse error"
  | Error errors ->
    check_parse_error
      errors
      "providers.runpod_mtp.credentials.key"
      "credential type 'env' requires non-empty 'key'"

let test_runtime_toml_trims_env_credential_key () =
  let content =
    runtime_toml_with_credentials
      {|
[providers.runpod_mtp.credentials]
type = "env"
key = " OLLAMA_CLOUD_API_KEY "
|}
  in
  match Runtime_toml.parse_string content with
  | Error _ -> fail "expected runtime TOML to parse"
  | Ok config ->
    (match config.providers with
     | [ provider ] ->
       (match provider.credentials with
        | Some (Runtime_schema.Env key) ->
          check string "trimmed env key" "OLLAMA_CLOUD_API_KEY" key
        | Some _ -> fail "expected env credential"
        | None -> fail "expected credential")
     | _ -> fail "expected one provider")

let test_runtime_toml_rejects_unknown_protocol () =
  let content =
    {|
[runtime]
default = "main"

[providers.invalid_protocol]
display-name = "Invalid protocol"
protocol = "future-wire"
endpoint = "https://invalid.example/v1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "invalid_protocol", model = "test_model" }]

[runtime.services.invalid_protocol.models.test_model]
max-context = 8192
tools-support = true
streaming = true
|}
  in
  match Runtime_toml.parse_string content with
  | Ok _ -> fail "expected runtime TOML to reject an unknown protocol"
  | Error errors ->
    check bool "rejects unknown protocol"
      true
      (List.exists
         (fun (err : Runtime_toml.parse_error) ->
            String.equal err.path "providers.invalid_protocol.protocol"
            && String.starts_with
                 ~prefix:"unknown protocol \"future-wire\": expected one of "
                 err.message)
         errors)

(* Only a provider id becomes a top-level table (its bindings), so only a
   provider id is refused for naming one; test_runtime_toml_namespace
   covers every name and shows model ids are not refused (#39539). *)
let test_runtime_toml_rejects_reserved_provider_ids () =
  let cases =
    [ ( "provider"
      , "providers.runtime"
      , {|
[providers.runtime]
display-name = "Reserved"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"
|} )
    ]
  in
  List.iter
    (fun (kind, path, content) ->
       match Runtime_toml.parse_string content with
       | Ok _ -> failf "expected reserved %s id to fail" kind
       | Error errors -> check_parse_error_contains errors path "reserved top-level")
    cases
;;

let test_runtime_toml_rejects_obsolete_top_level_namespaces () =
  List.iter
    (fun namespace ->
       let content = Printf.sprintf "[%s]\nlegacy = true\n" namespace in
       match Runtime_toml.parse_string content with
       | Ok _ -> failf "expected obsolete namespace %s to fail" namespace
       | Error errors ->
         check_parse_error
           errors
           namespace
           (Printf.sprintf
              "obsolete top-level namespace %S is not supported"
              namespace))
    [ "system"; "routes"; "profiles" ]
;;

let test_runtime_toml_accepts_messages_caching_capability () =
  let content =
    {|
[runtime]
default = "main"

[providers.anthropic]
display-name = "Anthropic"
protocol = "messages-http"
endpoint = "https://api.anthropic.com"
max-concurrent = 2

[providers.anthropic.capabilities]
uses-messages-caching = true

[runtime.orders.main]
steps = [{ service = "anthropic", model = "claude-opus-4" }]

[runtime.services.anthropic.models.claude-opus-4]
max-context = 200000
tools-support = true
streaming = true
|}
  in
  match Runtime_toml.parse_string content with
  | Error errors ->
    fail
      (errors
       |> List.map (fun (err : Runtime_toml.parse_error) ->
         err.path ^ ": " ^ err.message)
       |> String.concat "; ")
  | Ok config ->
    (match config.providers with
     | [ provider ] ->
       (match provider.Runtime_schema.capabilities with
        | Some caps ->
          check bool "uses_anthropic_caching from uses-messages-caching" true
            caps.uses_anthropic_caching
        | None -> fail "expected provider capabilities")
     | _ -> fail "expected one provider")

let test_runtime_adapter_uses_canonical_anthropic_headers () =
  let content =
    {|
[runtime]
default = "main"

[providers.claude]
display-name = "Anthropic"
protocol = "messages-http"
endpoint = "https://api.anthropic.com"

[runtime.orders.main]
steps = [{ service = "claude", model = "claude-opus-4" }]

[runtime.services.claude.models.claude-opus-4]
max-context = 200000
tools-support = true
streaming = true
|}
  in
  match Runtime_toml.parse_string content with
  | Error errors ->
    fail
      (errors
       |> List.map (fun (err : Runtime_toml.parse_error) ->
         err.path ^ ": " ^ err.message)
       |> String.concat "; ")
  | Ok config ->
    let expected =
      [ "anthropic-version", "2023-06-01"
      ; "Content-Type", "application/json"
      ]
    in
    check
      (list (pair string string))
      "canonical Anthropic defaults"
      expected
      (Runtime_provider_binding.default_headers_for_kind
         Llm_provider.Provider_config.Anthropic);
    (match config.bindings with
     | [ binding ] ->
       (match provider_config_for_binding config binding with
        | Error message -> fail message
        | Ok provider_config ->
          check
            (list (pair string string))
            "adapter uses canonical non-auth header defaults"
            expected
            provider_config.headers)
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

let kimi_runtime_toml =
  {|
[runtime]
default = "main"

[providers.kimi]
display-name = "Kimi Code Plan"
protocol = "messages-http"
endpoint = "https://example.invalid/kimi"

[providers.kimi.credentials]
type = "inline"
value = "test-kimi-key"

[runtime.orders.main]
steps = [{ service = "kimi", model = "kimi-for-coding" }]

[runtime.services.kimi.models.kimi-for-coding]
max-context = 256000
tools-support = true
streaming = true
|}

let kimi_runtime_config_or_fail () =
  match Runtime_toml.parse_string kimi_runtime_toml with
  | Ok cfg -> cfg
  | Error errors ->
    failf
      "expected Kimi runtime TOML to parse: %s"
      (String.concat
         "; "
         (List.map
            (fun (err : Runtime_toml.parse_error) ->
               Printf.sprintf "%s: %s" err.path err.message)
            errors))

let test_runtime_adapter_materializes_kimi_messages_http () =
  let cfg = kimi_runtime_config_or_fail () in
  match cfg.bindings with
  | [ binding ] ->
    (match provider_config_for_binding cfg binding with
     | Error msg -> failf "unexpected Kimi messages-http adapter error: %s" msg
     | Ok provider_cfg ->
       check string "base url" "https://example.invalid/kimi" provider_cfg.base_url;
       check string "request path" "/v1/messages" provider_cfg.request_path;
       check
         string
         "api key"
         "test-kimi-key"
         (Llm_provider.Secret.header_value provider_cfg.api_key);
       check
         (option string)
         "Kimi messages-http includes canonical anthropic-version header"
         (Some Llm_provider.Api_common.api_version)
         (normalized_header_value "anthropic-version" provider_cfg.headers);
       check
         (list (pair string string))
         "Kimi and Anthropic share default headers SSOT"
         (Runtime_provider_binding.default_headers_for_kind Llm_provider.Provider_config.Anthropic)
         (Runtime_provider_binding.default_headers_for_kind Llm_provider.Provider_config.Kimi);
       (match provider_cfg.kind with
        | Llm_provider.Provider_config.Kimi -> ()
        | other ->
          failf
            "expected Kimi provider kind, got %s"
            (Llm_provider.Provider_config.string_of_provider_kind other)))
  | bindings -> failf "expected one Kimi binding, got %d" (List.length bindings)

let unregistered_messages_http_toml =
  {|
[runtime]
default = "main"

[providers.local]
display-name = "Local Messages API"
protocol = "messages-http"
endpoint = "https://example.invalid/messages"

[runtime.orders.main]
steps = [{ service = "local", model = "model" }]

[runtime.services.local.models.model]
max-context = 8192
tools-support = true
streaming = true
|}

let incompatible_messages_http_toml =
  {|
[runtime]
default = "main"

[providers.deepseek]
display-name = "DeepSeek over wrong protocol"
protocol = "messages-http"
endpoint = "https://api.deepseek.com/v1/messages"

[runtime.orders.main]
steps = [{ service = "deepseek", model = "model" }]

[runtime.services.deepseek.models.model]
max-context = 8192
tools-support = true
streaming = true
|}

let test_runtime_adapter_rejects_unregistered_messages_http () =
  match Runtime_toml.parse_string unregistered_messages_http_toml with
  | Error errors ->
    failf
      "expected unregistered messages-http runtime TOML to parse: %s"
      (String.concat
         "; "
         (List.map
            (fun (err : Runtime_toml.parse_error) ->
               Printf.sprintf "%s: %s" err.path err.message)
            errors))
  | Ok cfg ->
    (match cfg.bindings with
     | [ binding ] ->
       (match provider_config_for_binding cfg binding with
        | Ok provider_cfg ->
          failf
            "unregistered messages-http provider must fail closed, got kind %s"
            (Llm_provider.Provider_config.string_of_provider_kind provider_cfg.kind)
        | Error _ -> ())
     | bindings -> failf "expected one local binding, got %d" (List.length bindings))

let test_runtime_adapter_rejects_incompatible_messages_http_kind () =
  match Runtime_toml.parse_string incompatible_messages_http_toml with
  | Error errors ->
    failf
      "expected incompatible messages-http runtime TOML to parse: %s"
      (String.concat
         "; "
         (List.map
            (fun (err : Runtime_toml.parse_error) ->
               Printf.sprintf "%s: %s" err.path err.message)
            errors))
  | Ok cfg ->
    (match cfg.bindings with
     | [ binding ] ->
       (match provider_config_for_binding cfg binding with
        | Ok provider_cfg ->
          failf
            "incompatible messages-http provider must fail closed, got kind %s"
            (Llm_provider.Provider_config.string_of_provider_kind provider_cfg.kind)
        | Error msg ->
          check
            bool
            "error names messages compatibility policy"
            true
            (String_util.contains_substring msg "messages-compatible");
          check
            bool
            "error names provider"
            true
            (String_util.contains_substring msg "deepseek"))
     | bindings -> failf "expected one DeepSeek binding, got %d" (List.length bindings))

let deepseek_runtime_toml =
  {|
[runtime]
default = "main"

[providers.deepseek]
display-name = "DeepSeek API"
protocol = "openai-compatible-http"
endpoint = "https://api.deepseek.com"
max-concurrent = 2

[providers.deepseek.credentials]
type = "env"
key = "DEEPSEEK_API_KEY"

[runtime.orders.main]
steps = [{ service = "deepseek", model = "deepseek-v4-pro" }]

[runtime.services.deepseek.models.deepseek-v4-pro]
max-context = 1000000
tools-support = true
thinking-support = true
streaming = true

[runtime.services.deepseek.models.deepseek-v4-pro.capabilities]
max-output-tokens = 384000
supports-tool-choice = true
thinking-control-format = "reasoning-effort"
supports-response-format-json = true
supports-structured-output = true
|}

let deepseek_runtime_config_or_fail () =
  match Runtime_toml.parse_string deepseek_runtime_toml with
  | Ok cfg -> cfg
  | Error errors ->
    failf
      "expected DeepSeek runtime TOML to parse: %s"
      (String.concat
         "; "
         (List.map
            (fun (err : Runtime_toml.parse_error) ->
               Printf.sprintf "%s: %s" err.path err.message)
            errors))

let deepseek_provider_config_or_fail () =
  let cfg = deepseek_runtime_config_or_fail () in
  match cfg.bindings with
  | [ binding ] ->
    (match provider_config_for_binding cfg binding with
     | Ok provider_cfg -> provider_cfg
     | Error msg -> failf "unexpected DeepSeek adapter error: %s" msg)
  | bindings -> failf "expected one DeepSeek binding, got %d" (List.length bindings)

let with_deepseek_env deepseek f = with_env "DEEPSEEK_API_KEY" deepseek f

let glm_coding_runtime_toml =
  {|
[runtime]
default = "main"

[providers.glm-coding]
display-name = "GLM Coding Plan"
protocol = "openai-compatible-http"
endpoint = "https://api.z.ai/api/coding/paas/v4"
max-concurrent = 3

[providers.glm-coding.credentials]
type = "env"
key = "ZAI_CODING_API_KEY"

[runtime.orders.main]
steps = [{ service = "glm-coding", model = "glm-5.2", preserve-thinking = true }]

[runtime.services.glm-coding.models."glm-5.2"]
max-context = 200000
tools-support = true
thinking-support = true
streaming = true

[runtime.services.glm-coding.models."glm-5.2".capabilities]
max-output-tokens = 128000
supports-tool-choice = false
supports-response-format-json = true
supports-structured-output = false
|}

let glm_coding_runtime_config_or_fail () =
  match Runtime_toml.parse_string glm_coding_runtime_toml with
  | Ok cfg -> cfg
  | Error errors ->
    failf
      "expected GLM Coding Plan runtime TOML to parse: %s"
      (String.concat
         "; "
         (List.map
            (fun (err : Runtime_toml.parse_error) ->
               Printf.sprintf "%s: %s" err.path err.message)
            errors))

let glm_coding_provider_config_or_fail () =
  let cfg = glm_coding_runtime_config_or_fail () in
  match cfg.bindings with
  | [ binding ] ->
    (match provider_config_for_binding cfg binding with
     | Ok provider_cfg -> provider_cfg
     | Error msg -> failf "unexpected GLM Coding Plan adapter error: %s" msg)
  | bindings ->
    failf "expected one GLM Coding Plan binding, got %d" (List.length bindings)

let with_glm_coding_env general coding f =
  with_env "ZAI_API_KEY" general (fun () -> with_env "ZAI_CODING_API_KEY" coding f)

let test_runtime_toml_accepts_deepseek_reasoning_effort_capability () =
  let model = only_model (deepseek_runtime_config_or_fail ()) in
  match model.capabilities with
  | Some caps ->
    check bool "reasoning effort parsed" true
      (caps.thinking_control_format = Runtime_schema.Reasoning_effort);
    check (option int) "max output" (Some 384000) caps.max_output_tokens
  | None -> fail "expected model capabilities"

let test_runtime_toml_accepts_chat_template_token_capability () =
  let toml =
    {|
[runtime]
default = "main"

[providers.ollama]
display-name = "Local Ollama"
protocol = "ollama-http"
endpoint = "http://localhost:11434"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "ollama", model = "gemma4" }]

[runtime.services.ollama.models.gemma4]
max-context = 262144
tools-support = true
thinking-support = true
streaming = true

[runtime.services.ollama.models.gemma4.capabilities]
thinking-control-format = "chat_template_token"
thinking-control-token = "<|think|>"
|}
  in
  match Runtime_toml.parse_string toml with
  | Error errors ->
    failf
      "expected Gemma4 runtime TOML to parse: %s"
      (String.concat
         "; "
         (List.map
            (fun (err : Runtime_toml.parse_error) ->
               Printf.sprintf "%s: %s" err.path err.message)
            errors))
  | Ok cfg ->
    (match (only_model cfg).capabilities with
     | Some caps ->
       check bool "chat template token parsed" true
         (caps.thinking_control_format
          = Runtime_schema.Chat_template_token "<|think|>")
     | None -> fail "expected model capabilities")

(* [ollama_cloud] serves two surfaces. Its catalog row declares
   [identity_kinds = ["ollama"; "openai_compat"]] and one [request_path],
   "/api/chat", which is the native Ollama one. A workspace that reaches it
   over the OpenAI-compatible surface must not get that path stamped on: it
   built https://ollama.com/v1/api/chat and 404'd 794 times across five
   keepers on 2026-09-06 (#33652), because a registry-declared path was taken
   whatever kind it belonged to. *)
let ollama_cloud_openai_compat_toml =
  {|
[runtime]
default = "main"

[providers.ollama_cloud]
display-name = "Ollama Cloud"
protocol = "openai-compatible-http"
endpoint = "https://ollama.com/v1"
max-concurrent = 2

[providers.ollama_cloud.credentials]
type = "env"
key = "OLLAMA_CLOUD_API_KEY"

[runtime.orders.main]
steps = [{ service = "ollama_cloud", model = "glm-5.3" }]

[runtime.services.ollama_cloud.models."glm-5.3"]
max-context = 262144
tools-support = true
streaming = true
|}

let test_openai_compat_surface_keeps_the_chat_completions_path () =
  with_env "OLLAMA_CLOUD_API_KEY" "oc-test-key" (fun () ->
    let cfg =
      match Runtime_toml.parse_string ollama_cloud_openai_compat_toml with
      | Ok cfg -> cfg
      | Error errors ->
        failf
          "expected ollama_cloud runtime TOML to parse: %s"
          (String.concat
             "; "
             (List.map
                (fun (err : Runtime_toml.parse_error) ->
                   Printf.sprintf "%s: %s" err.path err.message)
                errors))
    in
    match cfg.bindings with
    | [ binding ] ->
      (match provider_config_for_binding cfg binding with
       | Ok provider_cfg ->
         check bool "kind is the one the workspace declared" true
           (provider_cfg.kind = Llm_provider.Provider_config.OpenAI_compat);
         check string "base_url" "https://ollama.com/v1" provider_cfg.base_url;
         (* The catalog row's "/api/chat" belongs to its own kind, not this
            one, so the Chat-completions default stands. *)
         check string "request_path" "/chat/completions" provider_cfg.request_path
       | Error msg -> failf "unexpected ollama_cloud adapter error: %s" msg)
    | bindings ->
      failf "expected one ollama_cloud binding, got %d" (List.length bindings))
;;

let test_runtime_adapter_materializes_deepseek_openai_compat () =
  with_deepseek_env "ds-test-key" (fun () ->
    let provider_cfg = deepseek_provider_config_or_fail () in
    check bool "kind" true
      (provider_cfg.kind = Llm_provider.Provider_config.OpenAI_compat);
    check string "base_url" "https://api.deepseek.com" provider_cfg.base_url;
    check string "request_path" "/chat/completions" provider_cfg.request_path;
    check string "model_id" "deepseek-v4-pro" provider_cfg.model_id;
    check string "api key" "ds-test-key" (Llm_provider.Secret.header_value provider_cfg.api_key);
    check (option int) "max_context" (Some 1000000) provider_cfg.max_context;
    check (option int) "max_tokens is not synthesized from capability" None
      provider_cfg.max_tokens;
    check int "Authorization header count" 0
      (normalized_header_count "Authorization" provider_cfg.headers))

let test_runtime_adapter_max_tokens_wire_omission_and_explicit_override () =
  with_deepseek_env "ds-test-key" (fun () ->
    let provider_cfg = deepseek_provider_config_or_fail () in
    let body =
      Llm_provider.Backend_openai.build_request_assoc
        ~config:provider_cfg
        ~messages:[]
        ()
    in
    (match body with
     | `Assoc fields ->
       check bool "catalog capability does not become a wire max_tokens field"
         false
         (List.mem_assoc "max_tokens" fields)
     | _ -> fail "expected OpenAI request object");
    let explicit_cfg =
      { provider_cfg with Llm_provider.Provider_config.max_tokens = Some 2048 }
    in
    let explicit_body =
      Llm_provider.Backend_openai.build_request_assoc
        ~config:explicit_cfg
        ~messages:[]
        ()
    in
    match explicit_body with
    | `Assoc fields ->
      check (option (of_pp Yojson.Safe.pp))
        "explicit override reaches wire unchanged"
        (Some (`Int 2048))
        (List.assoc_opt "max_tokens" fields)
    | _ -> fail "expected explicit OpenAI request object")

let test_runtime_toml_accepts_glm_coding_capability () =
  let model = only_model (glm_coding_runtime_config_or_fail ()) in
  check (option bool) "thinking enabled" (Some true) model.thinking_support;
  check (option bool) "preserve thinking" (Some true) model.preserve_thinking;
  match model.capabilities with
  | Some caps ->
    check (option int) "max output" (Some 128000) caps.max_output_tokens;
    (* This test is about the parser accepting the declaration, so the
       declaration is what it asserts. *)
    check (option bool) "forced tool choice declared off" (Some false)
      caps.supports_tool_choice
  | None -> fail "expected model capabilities"

let test_runtime_adapter_materializes_glm_coding_provider () =
  with_glm_coding_env "general-key" "coding-key" (fun () ->
    let provider_cfg = glm_coding_provider_config_or_fail () in
    check bool "kind" true
      (provider_cfg.kind = Llm_provider.Provider_config.Glm);
    check string "base_url" "https://api.z.ai/api/coding/paas/v4"
      provider_cfg.base_url;
    check string "request_path" "/chat/completions" provider_cfg.request_path;
    check string "model_id" "glm-5.2" provider_cfg.model_id;
    check string "api key uses coding lane" "coding-key" (Llm_provider.Secret.header_value provider_cfg.api_key);
    check (option int) "max_context" (Some 200000) provider_cfg.max_context;
    check (option int) "max_tokens is not synthesized from capability" None
      provider_cfg.max_tokens;
    check int "Authorization header count" 0
      (normalized_header_count "Authorization" provider_cfg.headers))

let test_runtime_adapter_file_credentials () =
  let directory = Filename.temp_file "runtime-credentials-" "" in
  Sys.remove directory;
  Unix.mkdir directory 0o700;
  let path = Filename.concat directory "api-key" in
  let link = Filename.concat directory "linked-key" in
  let materialize path =
    let cfg =
      { Runtime_schema.providers =
          [ { runpod_provider with credentials = Some (File path) } ]
      ; models = [ qwen_model ]
      ; bindings = [ runpod_binding ]
      ; default_runtime_id = Some "runpod_mtp.qwen"
      ; keeper_assignments = []; media = Runtime_schema.empty_media_overrides; lane_decls = []; orders = Runtime_schema.no_orders
      ; exact_output_lane_decls = []; exec_ssh_endpoints = []; exec_ssh_endpoint_notes = []; browser = Browser_configuration.none; machines = Machine_configuration.default; operator_keeper_readers = Runtime_keeper_readers.Admins; spare_lane_id = None; media_readers = []; typesafeai = Masc_test_deps.shipped_typesafeai ()
      ; egress_allowlists = []; lsp_servers = []
      }
    in
    provider_config_for_binding cfg runpod_binding
  in
  let reject path expected =
    match materialize path with
    | Ok _ -> fail "unavailable credential unexpectedly materialized"
    | Error message -> check string "safe credential error" expected message
  in
  Fun.protect
    ~finally:(fun () ->
      List.iter (fun file -> if Sys.file_exists file then Sys.remove file) [ link; path ];
      Unix.rmdir directory)
    (fun () ->
      reject path "API credential file is missing";
      let write value =
        let channel = open_out_gen [ Open_wronly; Open_creat; Open_trunc ] 0o600 path in
        Fun.protect ~finally:(fun () -> close_out channel)
          (fun () -> output_string channel value)
      in
      write "  fixture-secret-token\n";
      (match materialize path with
       | Error message -> failf "file credential failed: %s" message
       | Ok config ->
         check string "file key reaches provider authentication" "fixture-secret-token"
           (Llm_provider.Secret.header_value config.api_key);
         check int "secret not duplicated in headers" 0
           (normalized_header_count "Authorization" config.headers));
      Unix.chmod path 0o644;
      reject path "API credential file must be owned by the current user and private";
      Unix.chmod path 0o600;
      Unix.symlink path link;
      reject link "API credential file could not be read as an owned regular file";
      write {|{"access_token":"fixture-secret-token"}|};
      reject path "API credential file must contain a raw API key, not a JSON credential document";
      write " \n";
      reject path "API credential file is empty";
      reject "relative-secret-path" "API credential file must use an absolute path")

let test_runtime_adapter_keeps_auth_out_of_headers () =
  let cfg =
    { Runtime_schema.providers = [ runpod_provider ]
    ; models = [ qwen_model ]
    ; bindings = [ runpod_binding ]
    ; default_runtime_id = Some "runpod_mtp.qwen"
    ; keeper_assignments = []
    ; media = Runtime_schema.empty_media_overrides
    ; lane_decls = []; orders = Runtime_schema.no_orders
    ; exact_output_lane_decls = []
    ; exec_ssh_endpoints = []; exec_ssh_endpoint_notes = []; browser = Browser_configuration.none; machines = Machine_configuration.default; operator_keeper_readers = Runtime_keeper_readers.Admins; spare_lane_id = None; media_readers = []; typesafeai = Masc_test_deps.shipped_typesafeai ()
    ; egress_allowlists = []
    ; lsp_servers = []
    }
  in
  match provider_config_for_binding cfg runpod_binding with
  | Error msg -> failf "unexpected adapter error: %s" msg
  | Ok provider_cfg ->
    check string "api key" "rp-test-token" (Llm_provider.Secret.header_value provider_cfg.api_key);
    check int "Authorization header count" 0
      (header_count "Authorization" provider_cfg.headers);
    check int "Content-Type header count" 1
      (header_count "Content-Type" provider_cfg.headers)

let test_runtime_adapter_filters_toml_auth_headers () =
  let provider =
    { runpod_provider with
      headers =
        Some
          [ "Authorization", "Bearer from-toml"
          ; "X-API-Key", "from-toml"
          ; "Content-Type", "application/custom+json"
          ; "X-Trace-Id", "trace-1"
          ]
    }
  in
  let cfg =
    { Runtime_schema.providers = [ provider ]
    ; models = [ qwen_model ]
    ; bindings = [ runpod_binding ]
    ; default_runtime_id = Some "runpod_mtp.qwen"
    ; keeper_assignments = []
    ; media = Runtime_schema.empty_media_overrides
    ; lane_decls = []; orders = Runtime_schema.no_orders
    ; exact_output_lane_decls = []
    ; exec_ssh_endpoints = []; exec_ssh_endpoint_notes = []; browser = Browser_configuration.none; machines = Machine_configuration.default; operator_keeper_readers = Runtime_keeper_readers.Admins; spare_lane_id = None; media_readers = []; typesafeai = Masc_test_deps.shipped_typesafeai ()
    ; egress_allowlists = []
    ; lsp_servers = []
    }
  in
  match provider_config_for_binding cfg runpod_binding with
  | Error msg -> failf "unexpected adapter error: %s" msg
  | Ok provider_cfg ->
    check string "api key" "rp-test-token" (Llm_provider.Secret.header_value provider_cfg.api_key);
    check int "Authorization header count" 0
      (normalized_header_count "Authorization" provider_cfg.headers);
    check int "x-api-key header count" 0
      (normalized_header_count "x-api-key" provider_cfg.headers);
    check int "Content-Type header count" 1
      (normalized_header_count "Content-Type" provider_cfg.headers);
    check
      (option string)
      "Content-Type override"
      (Some "application/custom+json")
      (normalized_header_value "Content-Type" provider_cfg.headers);
    check
      (option string)
      "non-auth custom header"
      (Some "trace-1")
      (normalized_header_value "X-Trace-Id" provider_cfg.headers)

let provider_cfg () =
  let cfg =
    { Runtime_schema.providers = [ runpod_provider ]
    ; models = [ qwen_model ]
    ; bindings = [ runpod_binding ]
    ; default_runtime_id = Some "runpod_mtp.qwen"
    ; keeper_assignments = []
    ; media = Runtime_schema.empty_media_overrides
    ; lane_decls = []; orders = Runtime_schema.no_orders
    ; exact_output_lane_decls = []
    ; exec_ssh_endpoints = []; exec_ssh_endpoint_notes = []; browser = Browser_configuration.none; machines = Machine_configuration.default; operator_keeper_readers = Runtime_keeper_readers.Admins; spare_lane_id = None; media_readers = []; typesafeai = Masc_test_deps.shipped_typesafeai ()
    ; egress_allowlists = []
    ; lsp_servers = []
    }
  in
  match provider_config_for_binding cfg runpod_binding with
  | Ok provider_cfg -> provider_cfg
  | Error msg -> failf "unexpected adapter error: %s" msg

(* --- provider_id capability qualification ---

   The adapter must stamp the runtime.toml [providers.<id>] table name into
   [Provider_config.provider_id]: it is the capability-catalog qualification
   key ([capability_provider_label] prefers it over the wire kind), and the
   AGENT_CORE contract (provider_config.mli, capabilities_for_config_model) only
   accepts an exact provider-scoped row once a provider is declared. Without
   it every OpenAI-compatible endpoint collapsed into the "openai_compat"
   label, which no catalog row carries — the 2026-07-15 boot-gate wipeout
   where all routed runtimes were reported catalog-missing. *)

let with_model_catalog toml f =
  match Llm_provider.Model_catalog.of_toml_string ~source:"inline-test-catalog" toml with
  | Error msg -> failf "test catalog parse failed: %s" msg
  | Ok catalog ->
    (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)) ~providers:(None)));
    Fun.protect ~finally:Llm_provider.Catalog_snapshot.reset f

(* The declaration is consumed by the materialized wire configuration as well
   as Keeper admission: multimodal=true alone must not send an unread PDF. *)
let materialized_document_config ~protocol ~capabilities =
  let toml = Printf.sprintf {|
[providers.runpod_mtp]
protocol = "%s"
endpoint = "https://example.invalid/v1"
[providers.runpod_mtp.credentials]
type = "inline"
value = "fixture-key"
[runtime.orders.main]
steps = [{ service = "runpod_mtp", model = "qwen" }]
[runtime.services.runpod_mtp.models.qwen]
max-context = 8192
tools-support = true
%s
|} protocol capabilities in
  let runtime = match Runtime_toml.parse_string toml with
    | Ok runtime -> runtime
    | Error errors -> failf "document fixture did not parse: %s"
        (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) ->
           e.path ^ ": " ^ e.message) errors)) in
  match runtime.bindings with
  | [ binding ] ->
    (match provider_config_for_binding runtime binding with
     | Ok config -> config
     | Error detail -> failf "document fixture did not materialize: %s" detail)
  | _ -> fail "document fixture must have one binding"

let test_document_declaration_reaches_catalogued_and_uncatalogued_wire () =
  let check_scope catalog = with_model_catalog catalog (fun () ->
    List.iter (fun (capabilities, expected) ->
      let config = materialized_document_config
        ~protocol:"openai-compatible-http" ~capabilities in
      let caps = match Llm_provider.Provider_config.capabilities_for_config_model config with
        | Some caps -> caps
        | None -> fail "document declaration lost materialized capabilities" in
      check bool "wire capability matches document declaration" expected caps.supports_document_input;
      let open Llm_provider.Types in
      let document = document_block ~media_type:"application/pdf" ~source:(Base64 "JVBERi0=") in
      let message = { role = User; content = [document]; name = None;
                      tool_call_id = None; origin = Conversation; metadata = [] } in
      let body = Llm_provider.Backend_openai.build_request_assoc ~config ~messages:[message] () in
      let rows = Yojson.Safe.Util.(body |> member "messages" |> to_list) in
      let content = Yojson.Safe.Util.(List.hd (List.rev rows) |> member "content") in
      if expected then
        let parts = Yojson.Safe.Util.to_list content in
        check bool "native document bytes reach the file part" true
          (List.exists (fun part ->
             Yojson.Safe.Util.member "type" part = `String "file"
             && Yojson.Safe.Util.(part |> member "file" |> member "file_data")
                = `String "data:application/pdf;base64,JVBERi0=") parts)
      else
        check bool "an undeclared PDF has no native file part" false
          (match content with
           | `List parts -> List.exists (fun part ->
               Yojson.Safe.Util.member "type" part = `String "file") parts
           | `String _ -> false
           | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
           | `Assoc _ ->
             fail "unexpected serialized user content"))
      [ "", false
      ; "capabilities = { supports-multimodal-inputs = true }", false
      ; "capabilities = { supports-document-input = false }", false
      ; "capabilities = { supports-document-input = true }", true ]) in
  (* The catalog declares document support so absence must actively narrow it.
     The provider preset case exercises a model with no matching catalog row. *)
  check_scope {|
[[models]]
model_id = "qwen"
provider_name = "runpod_mtp"
max_context_tokens = 8192
supports_document_input = true
|};
  check_scope {|
[[providers]]
id = "runpod_mtp"
kind = "openai_compat"
base_url = "https://example.invalid/v1"
request_path = "/chat/completions"
auth = "api-key"
capabilities_base = "openai_chat"
|}

let test_native_ollama_cannot_enable_document_input () =
  with_model_catalog {|
[[models]]
model_id = "qwen"
provider_name = "runpod_mtp"
max_context_tokens = 8192
supports_document_input = true
|} (fun () ->
    let config = materialized_document_config ~protocol:"ollama-http"
      ~capabilities:"capabilities = { supports-document-input = true }" in
    match Llm_provider.Provider_config.capabilities_for_config_model config with
    | None -> fail "Ollama document fixture lost capabilities"
    | Some caps -> check bool "native wire cannot acquire a document part" false
        caps.supports_document_input)

let test_adapter_stamps_declared_provider_id () =
  check
    (option string)
    "provider_id"
    (Some "runpod_mtp")
    (provider_cfg ()).provider_id

let test_provider_scoped_catalog_row_resolves_for_declared_provider () =
  with_model_catalog
    {|
[[models]]
model_id = "qwen"
provider_name = "runpod_mtp"
max_context_tokens = 160000
|}
    (fun () ->
       match
         Llm_provider.Provider_config.capabilities_for_config_model (provider_cfg ())
       with
       | Some caps ->
         check
           (option int)
           "max_context_tokens from provider-scoped row"
           (Some 160000)
           caps.Llm_provider.Capabilities.max_context_tokens
       | None -> fail "provider-scoped catalog row did not resolve")

let test_bare_catalog_row_stays_fail_closed_for_declared_provider () =
  with_model_catalog
    {|
[[models]]
model_id = "qwen"
max_context_tokens = 160000
|}
    (fun () ->
       match
         Llm_provider.Provider_config.capabilities_for_config_model (provider_cfg ())
       with
       | Some _ ->
         fail
           "bare catalog row must not satisfy a declared provider (exact \
            provider-scoped row required)"
       | None -> ())

let test_declared_thinking_capabilities_override_catalog () =
  with_model_catalog
    {|
[[models]]
model_id = "qwen"
provider_name = "runpod_mtp"
supports_system_prompt = true
max_output_tokens = 32768
supports_reasoning = true
thinking_control_format = "ollama_think"
|}
    (fun () ->
       let runtime_caps =
         { Runtime_schema.model_capabilities_default with
           thinking_control_format = Runtime_schema.No_thinking_control
         ; declared_thinking_control_format = Some Runtime_schema.No_thinking_control
         ; reasoning_streaming_format =
             Some (Runtime_schema.Delta_reasoning_field "reasoning_content")
         }
       in
       let model = { qwen_model with capabilities = Some runtime_caps } in
       let cfg =
         { Runtime_schema.providers = [ runpod_provider ]
         ; models = [ model ]
         ; bindings = [ runpod_binding ]
         ; default_runtime_id = Some "runpod_mtp.qwen"
         ; keeper_assignments = []
         ; media = Runtime_schema.empty_media_overrides
         ; lane_decls = []; orders = Runtime_schema.no_orders
         ; exact_output_lane_decls = []
         ; exec_ssh_endpoints = []; exec_ssh_endpoint_notes = []; browser = Browser_configuration.none; machines = Machine_configuration.default; operator_keeper_readers = Runtime_keeper_readers.Admins; spare_lane_id = None; media_readers = []; typesafeai = Masc_test_deps.shipped_typesafeai ()
         ; egress_allowlists = []
         ; lsp_servers = []
         }
       in
       let provider_cfg =
         match provider_config_for_binding cfg runpod_binding with
         | Ok provider_cfg -> provider_cfg
         | Error msg -> failf "unexpected adapter error: %s" msg
       in
       match Llm_provider.Provider_config.capabilities_for_config_model provider_cfg with
       | None -> fail "declared thinking capability override should resolve"
       | Some caps ->
         check bool "declared thinking control wins" true
           (caps.thinking_control_format
            = Llm_provider.Capabilities.No_thinking_control);
         check bool "sparse system prompt preserves catalog" true caps.supports_system_prompt;
         check bool "declared transport stream parser wins" true
           (caps.reasoning_streaming_format
            = Llm_provider.Capabilities.Delta_reasoning_field "reasoning_content");
         let body =
           Llm_provider.Backend_openai.build_request_assoc
             ~config:{ provider_cfg with max_tokens = Some 65536 }
             ~messages:[] ()
         in
         check int "sparse thinking override preserves catalog output ceiling on wire"
           32768 Yojson.Safe.Util.(body |> member "max_tokens" |> to_int))

let glm_vision_binding_config ?(model_id = "glm-unlisted") ~runtime_caps () =
  let provider = { runpod_provider with id = "glm-coding" } in
  let model =
    { qwen_model with id = model_id; api_name = model_id
    ; capabilities = Some runtime_caps }
  in
  let binding =
    { runpod_binding with provider_id = provider.id; model_id = model.id }
  in
  let cfg =
    { Runtime_schema.providers = [ provider ]; models = [ model ]
    ; bindings = [ binding ]; default_runtime_id = Some ("glm-coding." ^ model_id)
    ; keeper_assignments = []; media = Runtime_schema.empty_media_overrides; lane_decls = []; orders = Runtime_schema.no_orders
    ; exact_output_lane_decls = []; exec_ssh_endpoints = []; exec_ssh_endpoint_notes = []; browser = Browser_configuration.none; machines = Machine_configuration.default; operator_keeper_readers = Runtime_keeper_readers.Admins; spare_lane_id = None; media_readers = []; typesafeai = Masc_test_deps.shipped_typesafeai ()
    ; egress_allowlists = []; lsp_servers = [] }
  in
  match provider_config_for_binding cfg binding with
  | Ok config -> config
  | Error detail -> failf "vision binding failed: %s" detail

let check_vision_output_wire ~expected_wire_max_tokens config =
  with_env "MASC_KEEPER_VISION_MAX_OUTPUT_TOKENS" "65536" (fun () ->
    let body =
      Llm_provider.Backend_openai.build_request_assoc ~config
        ~messages:[] ()
    in
    check bool "absent request budget remains absent despite known ceiling" true
      (Yojson.Safe.Util.member "max_tokens" body = `Null);
    let vision = Keeper_vision_tool.provider_for_vision ~stated_thinking:None config in
    check (option int) "vision requests its configured default" (Some 65536)
      vision.max_tokens;
    let body =
      Llm_provider.Backend_openai.build_request_assoc ~config:vision
        ~messages:[] ()
    in
    check int "vision request max_tokens on the wire"
      expected_wire_max_tokens Yojson.Safe.Util.(body |> member "max_tokens" |> to_int))

(* 2026-11-04: an uncatalogued model on a categorical reasoning-effort wire
   whose row names an effort was refused before dispatch — "no declared
   categorical reasoning-effort contract" — and no runtime.toml key could
   answer that refusal. The accepted list now travels from the model's
   capabilities block into the resolved contract; the without-half of this
   test is the outage that motivated it. *)
let uncatalogued_effort_binding ~runtime_caps =
  let provider = { runpod_provider with id = "opencode_go" } in
  let model =
    { qwen_model with
      id = "opencode-go-uncatalogued-model"
    ; api_name = "uncatalogued-effort-model"
    ; reasoning_effort = Some Llm_provider.Reasoning_effort.Low
    ; capabilities = Some runtime_caps
    }
  in
  let binding =
    { runpod_binding with provider_id = provider.id; model_id = model.id }
  in
  let cfg =
    { Runtime_schema.providers = [ provider ]; models = [ model ]
    ; bindings = [ binding ]; default_runtime_id = Some "opencode_go.opencode-go-uncatalogued-model"
    ; keeper_assignments = []; media = Runtime_schema.empty_media_overrides; lane_decls = []; orders = Runtime_schema.no_orders
    ; exact_output_lane_decls = []; exec_ssh_endpoints = []; exec_ssh_endpoint_notes = []
    ; browser = Browser_configuration.none; machines = Machine_configuration.default; operator_keeper_readers = Runtime_keeper_readers.Admins; spare_lane_id = None; media_readers = []
    ; typesafeai = Masc_test_deps.shipped_typesafeai ()
    ; egress_allowlists = []; lsp_servers = [] }
  in
  match provider_config_for_binding cfg binding with
  | Ok config -> config
  | Error detail -> failf "effort binding failed: %s" detail

let test_accepted_reasoning_efforts_declared_on_the_runtime_block_admit_the_requested_effort () =
  let config =
    uncatalogued_effort_binding
      ~runtime_caps:
        { Runtime_schema.model_capabilities_default with
          thinking_control_format = Runtime_schema.Reasoning_effort
        ; accepted_reasoning_efforts =
            Some
              [ Llm_provider.Reasoning_effort.Low
              ; Llm_provider.Reasoning_effort.High
              ; Llm_provider.Reasoning_effort.Max ] }
  in
  (match Llm_provider.Provider_config.validate_reasoning_effort_request config with
   | Ok () -> ()
   | Error _ ->
     check bool "a declared accepted list admits the requested effort" true false);
  let refused =
    uncatalogued_effort_binding
      ~runtime_caps:
        { Runtime_schema.model_capabilities_default with
          thinking_control_format = Runtime_schema.Reasoning_effort }
  in
  (match Llm_provider.Provider_config.validate_reasoning_effort_request refused with
   | Error message ->
     let needle = "has no declared categorical reasoning-effort contract" in
     let n = String.length needle in
     let rec contains i =
       i + n <= String.length message
       && (String.sub message i n = needle || contains (i + 1))
     in
     check bool "without the list the refusal names the undeclared contract" true
       (contains 0)
   | Ok () ->
     check bool "without the list the effort is still refused" true false)

let test_runtime_max_only_capability_overrides_provider_base_on_wire () =
  with_model_catalog
    {|
[[providers]]
id = "glm-coding"
kind = "glm"
base_url = "https://example.invalid/v4"
request_path = "/chat/completions"
auth = "api-key"
capabilities_base = "glm"
|}
    (fun () ->
       let baseline =
         glm_vision_binding_config
           ~runtime_caps:Runtime_schema.model_capabilities_default ()
       in
       let baseline_caps =
         match Llm_provider.Provider_config.capabilities_for_config_model baseline with
         | Some caps -> caps | None -> fail "provider base must resolve"
       in
       check (option int) "fixture reaches broader provider ceiling"
         (Some 40960) baseline_caps.max_output_tokens;
       let config =
         glm_vision_binding_config
           ~runtime_caps:{ Runtime_schema.model_capabilities_default with
             max_output_tokens = Some 32768 } ()
       in
       (match Llm_provider.Provider_config.capabilities_for_config_model config with
        | None -> fail "explicit model ceiling lost provider capabilities"
        | Some caps ->
          check bool "max-only declaration preserves provider reasoning contract"
            baseline_caps.supports_reasoning caps.supports_reasoning);
       check_vision_output_wire ~expected_wire_max_tokens:32768 config)

(* The chain no other test joins: embedded catalog row -> Runtime_adapter ->
   Keeper_vision_tool.provider_for_vision -> wire. glm-5.4 under glm-coding
   declares max_output_tokens 131072 (models.toml, image input), so the
   65536-token vision request passes the clamp unchanged. Without that row
   the binding falls to the glm provider default of 40960, which would put
   40960 on the wire. *)
let test_embedded_glm_vision_catalog_ceiling_reaches_wire () =
  let previous = Llm_provider.Catalog_snapshot.current () in
  (Llm_provider.Catalog_snapshot.reset ());
  Fun.protect
    ~finally:(fun () ->
      Llm_provider.Catalog_snapshot.publish previous)
    (fun () ->
       let config =
         glm_vision_binding_config ~model_id:"glm-5.4"
           ~runtime_caps:Runtime_schema.model_capabilities_default ()
       in
       (match Llm_provider.Provider_config.capabilities_for_config_model config with
        | None -> fail "glm-coding glm-5.4 must resolve an embedded catalog row"
        | Some caps ->
          check (option int) "embedded row declares its own output ceiling"
            (Some 131072) caps.max_output_tokens);
       check_vision_output_wire ~expected_wire_max_tokens:65536 config)

(* Audit F2: TOML keep-alive / num-ctx must reach the wire-level
   Provider_config. Before the fix the adapter dropped both binding
   fields, so keep_alive fell back to AGENT_CORE_OLLAMA_KEEP_ALIVE / "-1" and
   num_ctx to the Ollama Modelfile default. *)
let ollama_keep_alive_runtime_toml =
  {|
[runtime]
default = "main"

[providers.ollama]
display-name = "Local Ollama"
protocol = "ollama-http"
endpoint = "http://localhost:11434"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "ollama", model = "qwen-local", keep-alive = "30m", num-ctx = 16384 }]

[runtime.services.ollama.models.qwen-local]
max-context = 32768
tools-support = true
streaming = true
|}

let test_shared_dispatch_is_bound_to_the_declared_host_account () =
  let source =
    String.split_on_char '\n' ollama_keep_alive_runtime_toml
    |> List.map (function "[providers.ollama]" as header -> header ^ "\nadmission-account = \"team\""
      | line -> line)
    |> String.concat "\n" in
  let shared = {|
[providers.ollama.shared-dispatch]
origin = "https://coordinator.invalid"
authority-id = "019b0000-0000-7000-8000-000000000001"
service-token-file = "/private/worker/credential"
state-dir = "/private/worker/state"
timeout-s = 2.0
|} in
  let cfg = Result.get_ok (Runtime_toml.parse_string (source ^ shared)) in
  let host = Result.get_ok (provider_config_for_binding cfg (List.hd cfg.bindings)) in
  check bool "host has a physical send authority" true (Option.is_some host.generation_authority);
  let owner = Result.get_ok (Authz_types.Provider_account_id.of_string "private-provider") in
  let person = Runtime_account_access.seal_person_api ~provider_account_id:owner host in
  let private_cfg = Runtime_account_access.api_declaration person in
  check bool "person's key has its own account" true (Option.is_none private_cfg.admission_account);
  check bool "person cannot use the host worker" true (Option.is_none private_cfg.generation_authority);
  let alias = {|
[providers.extra]
protocol = "ollama-http"
endpoint = "https://other.invalid"
admission-account = "team"
|} in
  match Runtime_toml.parse_string (source ^ shared ^ alias) with
  | Ok _ -> fail "alias without the same authority accepted"
  | Error errors -> check bool "refusal identifies the uncoordinated alias" true
      (List.exists (fun (e : Runtime_toml.parse_error) ->
         e.message = "Every enabled alias of this admission-account must use the same dispatch authority") errors)

let test_runtime_adapter_threads_binding_keep_alive_and_num_ctx () =
  match Runtime_toml.parse_string ollama_keep_alive_runtime_toml with
  | Error errors ->
    failf
      "expected Ollama keep-alive runtime TOML to parse: %s"
      (String.concat
         "; "
         (List.map
            (fun (err : Runtime_toml.parse_error) ->
               Printf.sprintf "%s: %s" err.path err.message)
            errors))
  | Ok cfg ->
    (match cfg.bindings with
     | [ binding ] ->
       check (option string) "binding keep_alive parsed" (Some "30m")
         binding.Runtime_schema.keep_alive;
       check (option int) "binding num_ctx parsed" (Some 16384)
         binding.Runtime_schema.num_ctx;
       (match provider_config_for_binding cfg binding with
        | Error msg -> failf "unexpected adapter error: %s" msg
        | Ok provider_cfg ->
          check bool "kind" true
            (provider_cfg.kind = Llm_provider.Provider_config.Ollama);
          check (option string) "provider config keep_alive" (Some "30m")
            provider_cfg.keep_alive;
          check (option int) "provider config num_ctx" (Some 16384)
            provider_cfg.num_ctx)
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

let test_runtime_adapter_leaves_keep_alive_and_num_ctx_unset_by_default () =
  let provider_cfg = provider_cfg () in
  check (option string) "keep_alive unset without TOML value" None
    provider_cfg.keep_alive;
  check (option int) "num_ctx unset without TOML value" None
    provider_cfg.num_ctx

let runtime_or_fail ?(provider = runpod_provider) () =
  let cfg =
    { Runtime_schema.providers = [ provider ]
    ; models = [ qwen_model ]
    ; bindings = [ runpod_binding ]
    ; default_runtime_id = Some "runpod_mtp.qwen"
    ; keeper_assignments = []
    ; media = Runtime_schema.empty_media_overrides
    ; lane_decls = []; orders = Runtime_schema.no_orders
    ; exact_output_lane_decls = []
    ; exec_ssh_endpoints = []; exec_ssh_endpoint_notes = []; browser = Browser_configuration.none; machines = Machine_configuration.default; operator_keeper_readers = Runtime_keeper_readers.Admins; spare_lane_id = None; media_readers = []; typesafeai = Masc_test_deps.shipped_typesafeai ()
    ; egress_allowlists = []
    ; lsp_servers = []
    }
  in
  match Runtime_instance.of_binding cfg runpod_binding with
  | Ok runtime -> runtime
  | Error reason ->
    failf
      "expected runtime binding to materialize: %s"
      (Runtime_config_error.string_of_drop_reason reason)

let agent_core_provider_config_or_fail runtime =
  match runtime.Runtime_instance.execution with
  | Runtime_execution.Agent_core sealed -> Masc_test_deps.api_config sealed
  | Runtime_execution.Codex_app_server _
  | Runtime_execution.Claude_code _
  | Runtime_execution.Acp _ ->
    fail "expected Agent Core runtime"

let test_dispatch_rejects_missing_declared_env_credential () =
  let env_key = "MASC_TEST_DISPATCH_CREDENTIAL_MISSING_5D72C48E" in
  with_env env_key "" (fun () ->
    let provider =
      { runpod_provider with credentials = Some (Runtime_schema.Env env_key) }
    in
    let runtime = runtime_or_fail ~provider () in
    let provider_config = agent_core_provider_config_or_fail runtime in
    match Runtime_instance.validate_dispatch_credential ~provider_config runtime with
    | Error
        ((Runtime_instance.Required_env_credential_missing
            { provider_id; env_key = actual_env_key }) as error) ->
      check string "provider id" "runpod_mtp" provider_id;
      check string "env key" env_key actual_env_key;
      (match Runtime_instance.dispatch_credential_error_to_core_error error with
       | Agent_core.Error.Config (Agent_core.Error.MissingEnvVar { var_name }) ->
         check string "typed missing credential env" env_key var_name
       | core_error ->
         failf
           "expected MissingEnvVar, got: %s"
           (Agent_core.Error.to_string core_error))
    | Error error ->
      failf
        "expected missing env credential, got: %s"
        (Runtime_instance.dispatch_credential_error_to_string error)
    | Ok () -> fail "expected dispatch credential validation to fail");
  let check_unavailable credential expected_carrier =
    let provider = { runpod_provider with credentials = Some credential } in
    let runtime = runtime_or_fail ~provider () in
    let provider_config = agent_core_provider_config_or_fail runtime in
    match Runtime_instance.validate_dispatch_credential ~provider_config runtime with
    | Error (Runtime_instance.Declared_credential_unavailable _ as error) ->
      (match Runtime_instance.dispatch_credential_error_to_core_error error with
       | Agent_core.Error.Config
           (Agent_core.Error.CredentialUnavailable
              { provider_id; carrier }) ->
         check string "unavailable provider id" "runpod_mtp" provider_id;
         check bool "typed unavailable carrier" true (carrier = expected_carrier)
       | core_error ->
         failf
           "expected CredentialUnavailable, got: %s"
           (Agent_core.Error.to_string core_error))
    | Error error ->
      failf
        "expected unavailable credential, got: %s"
        (Runtime_instance.dispatch_credential_error_to_string error)
    | Ok () -> fail "expected unavailable credential validation to fail"
  in
  check_unavailable
    (Runtime_schema.Inline "")
    Agent_core.Error.InlineCredential
  (* File credentials now fail during materialization, before a dispatchable
     runtime exists; the file materialization case above covers that boundary. *)

let test_dispatch_accepts_transformed_or_credential_free_provider () =
  let env_key = "MASC_TEST_DISPATCH_CREDENTIAL_TRANSFORM_0187ABCE" in
  with_env env_key "" (fun () ->
    let provider =
      { runpod_provider with credentials = Some (Runtime_schema.Env env_key) }
    in
    let runtime = runtime_or_fail ~provider () in
    let provider_config = agent_core_provider_config_or_fail runtime in
    let transformed_provider_config =
      { provider_config with
        Llm_provider.Provider_config.api_key =
          Llm_provider.Secret.of_string "injected-at-dispatch"
      }
    in
    check (result unit reject) "transformed credential" (Ok ())
      (Runtime_instance.validate_dispatch_credential
         ~provider_config:transformed_provider_config
         runtime));
  let provider = { runpod_provider with credentials = None } in
  let runtime = runtime_or_fail ~provider () in
  let provider_config = agent_core_provider_config_or_fail runtime in
  check (result unit reject) "credential-free provider" (Ok ())
    (Runtime_instance.validate_dispatch_credential ~provider_config runtime)

(* Two catalog rows that take an API key ([glm-coding], [openrouter]) and one
   that does not ([ollama]). [declare] names the rows that carry a
   [credentials] block; the others leave the request without an auth header
   unless dispatch turns it away. *)
let keyed_rows_runtime ~declare ~provider_id =
  let credentials id =
    if List.mem id declare
    then Printf.sprintf {|[providers.%s.credentials]
type = "inline"
value = "fixture-key"
|} id
    else ""
  in
  let toml = Printf.sprintf
    {|[runtime]
default = "main"
[providers.glm-coding]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
%s
[providers.openrouter]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
%s
[providers.ollama]
protocol = "ollama-http"
endpoint = "http://127.0.0.1:2"
[runtime.orders.main]
steps = [
  { service = "glm-coding", model = "probe-model", max-tokens = 1024 },
  { service = "openrouter", model = "probe-model", max-tokens = 1024 },
  { service = "ollama", model = "probe-model", max-tokens = 1024 },
]
[runtime.services.glm-coding.models.probe-model]
tools-support = true
capabilities = { max-output-tokens = 4096 }
[runtime.services.openrouter.models.probe-model]
tools-support = true
capabilities = { max-output-tokens = 4096 }
[runtime.services.ollama.models.probe-model]
tools-support = true
capabilities = { max-output-tokens = 4096 }
|} (credentials "glm-coding") (credentials "openrouter")
  in
  match Runtime_toml.parse_string toml with
  | Error errors ->
    failf "keyed rows config failed: %s"
      (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) ->
           e.path ^ ": " ^ e.message) errors))
  | Ok cfg ->
    (match
       List.find_opt
         (fun (b : Runtime_schema.binding) -> String.equal b.provider_id provider_id)
         cfg.bindings
     with
     | None -> failf "no binding for %s" provider_id
     | Some binding ->
       (match Runtime_instance.of_binding cfg binding with
        | Ok runtime -> runtime
        | Error reason ->
          failf "%s did not materialize: %s" provider_id
            (Runtime_config_error.string_of_drop_reason reason)))

let test_dispatch_rejects_undeclared_keyed_row () =
  let runtime = keyed_rows_runtime ~declare:[] ~provider_id:"glm-coding" in
  let provider_config = agent_core_provider_config_or_fail runtime in
  check bool "the row carries no secret" true
    (Llm_provider.Secret.is_empty provider_config.api_key);
  match Runtime_instance.validate_dispatch_credential ~provider_config runtime with
  | Error (Runtime_instance.Undeclared_credential { provider_id } as error) ->
    check string "provider id" "glm-coding" provider_id;
    check string "message names the block to add"
      "provider \"glm-coding\" requires an API key and declares no credential: add \
       [providers.glm-coding.credentials] with the environment variable that holds it"
      (Runtime_instance.dispatch_credential_error_to_string error);
    (match Runtime_instance.dispatch_credential_error_to_core_error error with
     | Agent_core.Error.Config
         (Agent_core.Error.CredentialUnavailable { provider_id; carrier }) ->
       check string "typed provider id" "glm-coding" provider_id;
       check bool "typed undeclared carrier" true
         (carrier = Agent_core.Error.UndeclaredCredential)
     | core_error ->
       failf "expected CredentialUnavailable, got: %s"
         (Agent_core.Error.to_string core_error))
  | Error error ->
    failf "expected undeclared credential, got: %s"
      (Runtime_instance.dispatch_credential_error_to_string error)
  | Ok () -> fail "an undeclared keyed row was let through to dispatch"

let test_dispatch_rejects_only_the_undeclared_sibling_row () =
  let declare = [ "glm-coding" ] in
  let declared = keyed_rows_runtime ~declare ~provider_id:"glm-coding" in
  check (result unit reject) "declared row dispatches" (Ok ())
    (Runtime_instance.validate_dispatch_credential
       ~provider_config:(agent_core_provider_config_or_fail declared)
       declared);
  let bare = keyed_rows_runtime ~declare ~provider_id:"openrouter" in
  match
    Runtime_instance.validate_dispatch_credential
      ~provider_config:(agent_core_provider_config_or_fail bare)
      bare
  with
  | Error (Runtime_instance.Undeclared_credential { provider_id }) ->
    check string "only the missing row is named" "openrouter" provider_id
  | Error error ->
    failf "expected undeclared credential, got: %s"
      (Runtime_instance.dispatch_credential_error_to_string error)
  | Ok () -> fail "the undeclared sibling row was let through"

let test_dispatch_accepts_auth_none_row_without_credentials () =
  let runtime = keyed_rows_runtime ~declare:[] ~provider_id:"ollama" in
  check (result unit reject) "auth = none needs no credential block" (Ok ())
    (Runtime_instance.validate_dispatch_credential
       ~provider_config:(agent_core_provider_config_or_fail runtime)
       runtime)

let test_runtime_of_binding_preserves_failure_reason () =
  let cfg =
    { Runtime_schema.providers = [ runpod_provider ]
    ; models = [ qwen_model ]
    ; bindings = [ runpod_binding ]
    ; default_runtime_id = Some "runpod_mtp.qwen"
    ; keeper_assignments = []
    ; media = Runtime_schema.empty_media_overrides
    ; lane_decls = []; orders = Runtime_schema.no_orders
    ; exact_output_lane_decls = []
    ; exec_ssh_endpoints = []; exec_ssh_endpoint_notes = []; browser = Browser_configuration.none; machines = Machine_configuration.default; operator_keeper_readers = Runtime_keeper_readers.Admins; spare_lane_id = None; media_readers = []; typesafeai = Masc_test_deps.shipped_typesafeai ()
    ; egress_allowlists = []
    ; lsp_servers = []
    }
  in
  match Runtime_instance.of_binding cfg { runpod_binding with enabled = false } with
  | Ok _ -> fail "expected disabled binding materialization to fail"
  | Error Runtime_config_error.Binding_disabled ->
    check string "disabled binding reason"
      "binding is disabled by runtime.toml"
      (Runtime_config_error.string_of_drop_reason Runtime_config_error.Binding_disabled)
  | Error other ->
    failf
      "expected Binding_disabled, got %s"
      (Runtime_config_error.string_of_drop_reason other)

let with_dashboard_probe_http_get hook f =
  Server_dashboard_http_runtime_info.set_dashboard_runtime_provider_http_get_for_tests
    hook;
  Fun.protect
    ~finally:(fun () ->
      Server_dashboard_http_runtime_info.clear_dashboard_runtime_provider_http_get_for_tests ())
    f

let first_provider_probe json =
  match Yojson.Safe.Util.(member "providers" json |> to_list) with
  | provider :: _ -> provider
  | [] -> fail "expected at least one provider probe"

let dashboard_probe_missing_auth_calls = ref 0

let assert_dashboard_runtime_probe_reachable runtime =
  let reachable_json =
    with_dashboard_probe_http_get
      (fun ~url ~headers ~timeout_sec:_ ->
         check string "models probe URL"
           "https://example-runpod.proxy.runpod.net/v1/models"
           url;
         check bool "auth header present" true
           (Option.is_some (normalized_header_value "authorization" headers));
         check bool "auth header is bearer" true
           (match normalized_header_value "authorization" headers with
            | Some value -> String.starts_with ~prefix:"Bearer " value
            | None -> false);
         Ok
           ( 200
           , [ "content-type", "application/json" ]
           , {|{"data":[{"id":"qwen"}]}|} ))
      (fun () ->
         Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
           ~default_id:"runpod_mtp.qwen" [ runtime ])
  in
  let reachable_provider = first_provider_probe reachable_json in
  check string "provider status" "reachable"
    Yojson.Safe.Util.(member "status" reachable_provider |> to_string);
  check int "http status" 200
    Yojson.Safe.Util.(member "http_status" reachable_provider |> to_int);
  check int "model count" 1
    Yojson.Safe.Util.(member "model_count" reachable_provider |> to_int);
  let () =
    check bool "payload redacts inline token" false
      (String_util.contains_substring
         (Yojson.Safe.to_string reachable_json)
         "rp-test-token")
  in
  ()

let assert_dashboard_runtime_probe_missing_auth ~env_key runtime =
  dashboard_probe_missing_auth_calls := 0;
  Server_dashboard_http_runtime_info.set_dashboard_runtime_provider_http_get_for_tests
    (fun ~url:_ ~headers:_ ~timeout_sec:_ ->
       incr dashboard_probe_missing_auth_calls;
       Ok (200, [], {|{"data":[]}|}));
  let json =
    Fun.protect
      ~finally:(fun () ->
        Server_dashboard_http_runtime_info.clear_dashboard_runtime_provider_http_get_for_tests ())
      (fun () ->
         Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
           ~default_id:"runpod_mtp.qwen" [ runtime ])
  in
  let provider = first_provider_probe json in
  check int "missing auth does not execute HTTP" 0
    !dashboard_probe_missing_auth_calls;
  check string "provider status" "missing_auth"
    (Yojson.Safe.Util.(member "status" provider |> to_string));
  check string "credential kind" "env"
    (Yojson.Safe.Util.(member "auth_kind" provider |> to_string));
  check bool "payload redacts missing environment credential name" false
    (String_util.contains_substring (Yojson.Safe.to_string json) env_key);
  check bool "provider not reachable" false
    (Yojson.Safe.Util.(member "reachable" provider |> to_bool));
  let () =
    check bool "probe not ok" false
      (Yojson.Safe.Util.(member "probe_ok" json |> to_bool))
  in
  ()

let assert_dashboard_runtime_probe_redacts_url_credentials () =
  let provider =
    { runpod_provider with
      transport =
        Runtime_schema.Http
          "https://user:secret@example-runpod.proxy.runpod.net/v1?token=secret#frag"
    }
  in
  let runtime = runtime_or_fail ~provider () in
  let json =
    with_dashboard_probe_http_get
      (fun ~url:_ ~headers:_ ~timeout_sec:_ -> Ok (200, [], {|{"data":[]}|}))
      (fun () ->
         Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
           ~default_id:"runpod_mtp.qwen" [ runtime ])
  in
  let provider = first_provider_probe json in
  check bool "payload redacts URL secrets" false
    (String_util.contains_substring (Yojson.Safe.to_string provider) "secret");
  check string "redacted endpoint URL"
    "https://example-runpod.proxy.runpod.net/v1"
    (Yojson.Safe.Util.(member "endpoint_url" provider |> to_string))

let test_dashboard_runtime_probe_reachability_contracts () =
  let runtime = runtime_or_fail () in
  assert_dashboard_runtime_probe_reachable runtime;
  assert_dashboard_runtime_probe_redacts_url_credentials ();
  let env_key = "MASC_TEST_RUNTIME_PROBE_TOKEN_MISSING_6F4C1D7A" in
  Unix.putenv env_key "";
  let provider =
    { runpod_provider with credentials = Some (Runtime_schema.Env env_key) }
  in
  let runtime = runtime_or_fail ~provider () in
  assert_dashboard_runtime_probe_missing_auth ~env_key runtime

let healthcheck_or_fail = function
  | Ok healthcheck -> healthcheck
  | Error message -> Alcotest.fail message

let test_dashboard_runtime_probe_uses_declared_healthcheck () =
  List.iter
    (fun (endpoint, healthcheck, expected_url) ->
      let provider =
        { runpod_provider with
          transport = Runtime_schema.Http endpoint
        ; request_path = Some "/v1/responses"
        ; healthcheck = Some (healthcheck_or_fail healthcheck)
        }
      in
      let runtime = runtime_or_fail ~provider () in
      let json =
        with_dashboard_probe_http_get
          (fun ~url ~headers ~timeout_sec:_ ->
             check string "probe uses the declared healthcheck" expected_url url;
             check (option string) "uses the selected HTTP credential"
               (Some "Bearer rp-test-token")
               (normalized_header_value "authorization" headers);
             Ok (200, [], {|{"data":[{"id":"gpt"}]}|}))
          (fun () ->
             Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
               [ runtime ])
      in
      let open Yojson.Safe.Util in
      let row = first_provider_probe json in
      check bool "metadata GET reached the provider" true
        (row |> member "reachable" |> to_bool);
      check int "reads the model list" 1 (row |> member "model_count" |> to_int))
    [ ( "https://api.openai.com"
      , Runtime_schema.healthcheck_path "/v1/models"
      , "https://api.openai.com/v1/models" )
    ; ( "https://example.invalid/gateway/v1/?scope=read"
      , Runtime_schema.healthcheck_path "/models"
      , "https://example.invalid/gateway/v1/models?scope=read" )
      (* A Runpod Serverless endpoint would start a worker to list its models;
         its status URL on another host does not. *)
    ; ( "https://abc123.api.runpod.ai/v1"
      , Runtime_schema.healthcheck_url "https://api.runpod.ai/v2/abc123/health"
      , "https://api.runpod.ai/v2/abc123/health" )
    ]

(* The probe used to send every credential as a Bearer token. A Gemini runtime
   the keepers were using fine therefore answered auth_failed on the health
   surface, because the Generative Language API reads the key from
   x-goog-api-key. The header now comes from the same per-kind table the
   transport uses. *)
let test_dashboard_runtime_probe_auth_header_follows_provider_kind () =
  let provider =
    { runpod_provider with
      id = "runpod_mtp"
    ; display_name = "Gemini"
    ; protocol = "gemini-http"
    ; api_format = Runtime_schema.Gemini_api
    ; request_path = None
    ; wire_kind = None
    ; catalog_provider = None
    ; transport = Runtime_schema.Http "https://generativelanguage.googleapis.com/v1beta"
    ; credentials = Some (Runtime_schema.Inline "gm-test-key")
    }
  in
  let runtime = runtime_or_fail ~provider () in
  let json =
    with_dashboard_probe_http_get
      (fun ~url ~headers ~timeout_sec:_ ->
         check bool "models probe URL" true
           (String.ends_with ~suffix:"/v1beta/models" url);
         check (option string) "gemini key rides x-goog-api-key" (Some "gm-test-key")
           (normalized_header_value "x-goog-api-key" headers);
         check (option string) "no bearer token for a gemini key" None
           (normalized_header_value "authorization" headers);
         Ok (200, [ "content-type", "application/json" ], {|{"models":[{"name":"m"}]}|}))
      (fun () ->
         Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
           ~default_id:"runpod_mtp.qwen" [ runtime ])
  in
  let provider = first_provider_probe json in
  check string "provider status" "reachable"
    Yojson.Safe.Util.(member "status" provider |> to_string);
  check int "model count" 1
    Yojson.Safe.Util.(member "model_count" provider |> to_int)

let test_dashboard_runtime_probe_uses_messages_model_list () =
  let fixture = kimi_runtime_config_or_fail () in
  let provider = List.hd fixture.providers in
  let binding = List.hd fixture.bindings in
  List.iter
    (fun (endpoint, expected_query) ->
      let provider = { provider with transport = Runtime_schema.Http endpoint } in
      let cfg = { fixture with providers = [ provider ] } in
      let runtime =
        match Runtime_instance.of_binding cfg binding with
        | Ok runtime -> runtime
        | Error reason ->
          failf "expected a Messages runtime: %s"
            (Runtime_config_error.string_of_drop_reason reason)
      in
      let json =
        with_dashboard_probe_http_get
          (fun ~url ~headers ~timeout_sec:_ ->
            let uri = Uri.of_string url in
            check string "provider prefix and Messages version"
              "https://example.invalid/kimi/v1/models"
              (Uri.with_uri ~query:None uri |> Uri.to_string);
            check (option string) "preserve endpoint query" expected_query
              (Uri.get_query_param uri "scope");
            check (option string) "Messages credential header" (Some "test-kimi-key")
              (normalized_header_value "x-api-key" headers);
            check (option string) "Messages API version"
              (Some Llm_provider.Api_common.api_version)
              (normalized_header_value "anthropic-version" headers);
            Ok (200, [], {|{"data":[{"id":"kimi-for-coding"}]}|}))
          (fun () ->
            Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
              ~default_id:"kimi.kimi-for-coding" [ runtime ])
      in
      let open Yojson.Safe.Util in
      check string "model list probe status" "reachable"
        (first_provider_probe json |> member "status" |> to_string))
    [ "https://example.invalid/kimi", None
    ; "https://example.invalid/kimi/v1/", None
    ; "https://example.invalid/kimi/v1//", None
    ; "https://example.invalid/kimi/v1/models", None
    ; "https://example.invalid/kimi/?scope=read/", Some "read/"
    ]

(* Vertex authenticates with Application Default Credentials the probe cannot
   mint. It used to fall into the only unprobed arm, which answered
   invalid_execution_transport with the codex-app-server message; a correctly
   configured Vertex runtime showed as a broken transport. *)
let test_dashboard_runtime_probe_vertex_is_a_stated_skip () =
  let base_url =
    match
      Llm_provider.Vertex_endpoint.base_url
        ~project:"proj"
        ~location:(Llm_provider.Vertex_endpoint.Regional "us-central1")
    with
    | Ok url -> url
    | Error detail -> failf "vertex base url: %s" detail
  in
  let provider =
    { runpod_provider with
      display_name = "Vertex"
    ; protocol = "vertex-gemini"
    ; api_format = Runtime_schema.Vertex_gemini_api
    ; request_path = None
    ; wire_kind = None
    ; catalog_provider = None
    ; transport = Runtime_schema.Http base_url
    ; credentials = None
    }
  in
  let runtime = runtime_or_fail ~provider () in
  let calls = ref 0 in
  let json =
    with_dashboard_probe_http_get
      (fun ~url:_ ~headers:_ ~timeout_sec:_ ->
         incr calls;
         Ok (200, [], "{}"))
      (fun () ->
         Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
           ~default_id:"runpod_mtp.qwen" [ runtime ])
  in
  let provider = first_provider_probe json in
  check int "no HTTP request is made without a credential to send" 0 !calls;
  check string "provider status" "skipped_native_auth"
    Yojson.Safe.Util.(member "status" provider |> to_string);
  check bool "reachable is unknown, not false" true
    (Yojson.Safe.Util.(member "reachable" provider) = `Null);
  check bool "the error names the credential, not codex-app-server" true
    (String_util.contains_substring
       Yojson.Safe.Util.(member "error" provider |> to_string)
       "Application Default Credentials")

let test_dashboard_runtime_probe_groups_models_by_provider () =
  let second_model =
    { qwen_model with Runtime_schema.id = "qwen-2"; api_name = "qwen-2" }
  in
  let second_binding =
    { runpod_binding with
      Runtime_schema.model_id = second_model.id
    ; is_default = false
    }
  in
  let config =
    { Runtime_schema.providers = [ runpod_provider ]
    ; models = [ qwen_model; second_model ]
    ; bindings = [ runpod_binding; second_binding ]
    ; default_runtime_id = Some "runpod_mtp.qwen"
    ; keeper_assignments = []
    ; media = Runtime_schema.empty_media_overrides
    ; lane_decls = []; orders = Runtime_schema.no_orders
    ; exact_output_lane_decls = []
    ; exec_ssh_endpoints = []; exec_ssh_endpoint_notes = []; browser = Browser_configuration.none; machines = Machine_configuration.default; operator_keeper_readers = Runtime_keeper_readers.Admins; spare_lane_id = None; media_readers = []; typesafeai = Masc_test_deps.shipped_typesafeai ()
    ; egress_allowlists = []
    ; lsp_servers = []
    }
  in
  let runtime binding =
    match Runtime_instance.of_binding config binding with
    | Ok runtime -> runtime
    | Error reason ->
      failf "expected grouped runtime to materialize: %s" (Runtime_config_error.string_of_drop_reason reason)
  in
  let calls = ref 0 in
  let json =
    with_dashboard_probe_http_get
      (fun ~url:_ ~headers:_ ~timeout_sec:_ ->
         incr calls;
         Ok (200, [ "content-type", "application/json" ], {|{"data":[]}|}))
      (fun () ->
         Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
           ~default_id:"runpod_mtp.qwen"
           [ runtime runpod_binding; runtime second_binding ])
  in
  check int "one provider metadata request" 1 !calls;
  let providers = Yojson.Safe.Util.(member "providers" json |> to_list) in
  check (list string) "runtime rows preserved"
    [ "runpod_mtp.qwen"; "runpod_mtp.qwen-2" ]
    (List.map Yojson.Safe.Util.(fun row -> member "runtime_id" row |> to_string) providers);
  check int "reachable runtime projections" 2
    Yojson.Safe.Util.(member "summary" json |> member "reachable" |> to_int)

(* #52969: a capture that never saw a provider request classifies the failure
   as undispatched, so no execution capture can be claimed for it. *)
let test_runtime_agent_failure_without_attempt_is_undispatched () =
  let config =
    Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
      ~name:"agent_core-runpod_mtp.qwen"
      ~provider_cfg:(provider_cfg ())
      ~system_prompt:""
      ~tools:[]
  in
  let config =
    { config with runtime_id = Some "runpod_mtp.qwen" }
  in
  let error = Agent_core.Error.Internal "refused before dispatch" in
  match
    Runtime_agent.run_failure_of_capture (Runtime_agent.execution_capture config) error
  with
  | Runtime_agent.Failed_before_dispatch actual ->
    check string "the failure keeps its error"
      (Agent_core.Error.to_string error) (Agent_core.Error.to_string actual)
  | Runtime_agent.Failed_after_dispatch { runtime_observation = _; error = _ } ->
    fail "a capture without an attempt claimed a dispatched failure"

let test_runtime_agent_context_preserves_max_tokens_intent () =
  Eio_main.run (fun env ->
      let check_builder_max_tokens expected max_tokens =
        let config =
          Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
            ~name:"agent_core-runpod_mtp.qwen"
            ~provider_cfg:(provider_cfg ())
            ~system_prompt:""
            ~tools:[]
        in
        let config = { config with max_tokens } in
        let agent =
          Runtime_agent_context.create_agent
            ~net:(Eio.Stdenv.net env)
            ~config
            ()
        in
        check (option int) "fresh agent max_tokens intent" expected
          (Agent_core.Agent.state agent).config.max_tokens
      in
      check_builder_max_tokens None None;
      check_builder_max_tokens (Some 2048) (Some 2048))

let test_runtime_agent_context_preserves_provider_sampling_config () =
  let provider_cfg =
    { (provider_cfg ()) with
      Llm_provider.Provider_config.top_p = Some 0.91
    ; top_k = Some 42
    ; min_p = Some 0.07
    }
  in
  let config =
    Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
      ~name:"agent_core-runpod_mtp.qwen"
      ~provider_cfg
      ~system_prompt:""
      ~tools:[]
  in
  check (option (float 0.0001)) "config top_p" (Some 0.91) config.top_p;
  check (option int) "config top_k" (Some 42) config.top_k;
  check (option (float 0.0001)) "config min_p" (Some 0.07) config.min_p;
  Eio_main.run (fun env ->
      let agent =
        Runtime_agent_context.create_agent
          ~net:(Eio.Stdenv.net env)
          ~config
          ()
      in
      let agent_config = (Agent_core.Agent.state agent).config in
      check (option (float 0.0001)) "fresh agent top_p" (Some 0.91)
        agent_config.top_p;
      check (option int) "fresh agent top_k" (Some 42) agent_config.top_k;
      check (option (float 0.0001)) "fresh agent min_p" (Some 0.07)
        agent_config.min_p);
  let checkpoint =
    { provider_binding = None; Agent_core.Checkpoint.version = Agent_core.Checkpoint.checkpoint_version
    ; session_id = "session"
    ; agent_name = "agent_core-runpod_mtp.qwen"
    ; model = "qwen"
    ; system_prompt = Some ""
    ; messages = []
    ; usage = Agent_core.Types.empty_usage
    ; turn_count = 3
    ; created_at = 0.0
    ; tools = []
    ; tool_choice = None
    ; disable_parallel_tool_use = false
    ; temperature = Some 0.3
    ; top_p = Some 0.12
    ; top_k = Some 7
    ; min_p = Some 0.02
    ; reasoning_effort = None
    ; enable_thinking = None
    ; preserve_thinking = None
    ; response_format = (Agent_core.Types.default_config ~model:"qwen").response_format
    ; cache_system_prompt = false
    ; context = Agent_core.Context.create_sync ()
    ; pending_input = None
    ; working_context = None
    }
  in
  let prepared = Runtime_agent_context.prepare_resume ~config ~checkpoint ~transport:None in
  check (option (float 0.0001)) "resume checkpoint top_p" (Some 0.91)
    prepared.patched_checkpoint.top_p;
  check (option int) "resume checkpoint top_k" (Some 42)
    prepared.patched_checkpoint.top_k;
  check (option (float 0.0001)) "resume checkpoint min_p" (Some 0.07)
    prepared.patched_checkpoint.min_p;
  check (option (float 0.0001)) "resume agent top_p" (Some 0.91)
    prepared.agent_config.top_p;
  check (option int) "resume agent top_k" (Some 42)
    prepared.agent_config.top_k;
  check (option (float 0.0001)) "resume agent min_p" (Some 0.07)
    prepared.agent_config.min_p

(* A fresh agent and a resumed one take the same options (#48385): the
   approval callback, the AGENT_CORE tracer and the keeper-turn span link the
   runtime config carries reach both. *)
let test_runtime_agent_context_fresh_and_resumed_agents_share_options () =
  let tool_approval (_ : Agent_core.Hooks.tool_approval_request) =
    Agent_core.Hooks.Denied
  in
  let trace_link = Some ("keeper-trace", "keeper-span") in
  let config =
    { (Runtime_agent.default_config
         ~media_store:(Agent_core.History.Memory_store.create ())
         ~name:"agent_core-runpod_mtp.qwen"
         ~provider_cfg:(provider_cfg ())
         ~system_prompt:""
         ~tools:[])
      with
      tool_approval = Some tool_approval
    ; trace_link
    }
  in
  let check_options label (options : Agent_core.Agent.options) =
    check bool (label ^ " tool_approval") true
      (match options.tool_approval with
       | Some installed -> installed == tool_approval
       | None -> false);
    check bool (label ^ " tracer") true
      (options.tracer == Agent_core.Tracing.fmt);
    check (option (pair string string)) (label ^ " trace_link") trace_link
      options.trace_link
  in
  Runtime_agent_context.set_agent_core_tracer Agent_core.Tracing.fmt;
  Fun.protect
    ~finally:(fun () ->
      Runtime_agent_context.set_agent_core_tracer Agent_core.Tracing.null)
    (fun () ->
       Eio_main.run (fun env ->
           let agent =
             Runtime_agent_context.create_agent
               ~net:(Eio.Stdenv.net env)
               ~config
               ()
           in
           check_options "fresh" (Agent_core.Agent.options agent);
           let prepared =
             Runtime_agent_context.prepare_resume
               ~config
               ~checkpoint:(Agent_core.Agent.checkpoint agent)
               ~transport:None
           in
           check_options "resumed" prepared.options))

let test_runtime_agent_context_resume_patches_stale_response_format_to_base_contract () =
  let provider_cfg_with_response_format =
    let base = provider_cfg () in
    { base with
      Llm_provider.Provider_config.response_format = Agent_core.Types.JsonMode
    }
  in
  let config =
    Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
      ~name:"agent_core-runpod_mtp.qwen"
      ~provider_cfg:provider_cfg_with_response_format
      ~system_prompt:""
      ~tools:[]
  in
  let checkpoint =
    { provider_binding = None; Agent_core.Checkpoint.version = Agent_core.Checkpoint.checkpoint_version
    ; session_id = "session"
    ; agent_name = "agent_core-runpod_mtp.qwen"
    ; model = "qwen"
    ; system_prompt = Some ""
    ; messages = []
    ; usage = Agent_core.Types.empty_usage
    ; turn_count = 3
    ; created_at = 0.0
    ; tools = []
    ; tool_choice = None
    ; disable_parallel_tool_use = false
    ; temperature = Some 0.3
    ; top_p = None
    ; top_k = None
    ; min_p = None
    ; reasoning_effort = None
    ; enable_thinking = None
    ; preserve_thinking = None
    ; response_format = Agent_core.Types.Off
    ; cache_system_prompt = false
    ; context = Agent_core.Context.create_sync ()
    ; pending_input = None
    ; working_context = None
    }
  in
  let prepared = Runtime_agent_context.prepare_resume ~config ~checkpoint ~transport:None in
  let expected_response_format =
    provider_cfg_with_response_format.Llm_provider.Provider_config.response_format
  in
  check bool "resume patches checkpoint response_format to base contract" true
    (prepared.patched_checkpoint.Agent_core.Checkpoint.response_format
     = expected_response_format)

let test_runtime_agent_context_leaves_tool_choice_unset_with_tools () =
  let tool =
    Agent_core.Tool.create
      ~name:"probe_tool"
      ~description:"probe tool"
      ~parameters:[]
      (fun _input -> Ok { content = "ok"; content_blocks = None; _meta = None })
  in
  let config =
    Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
      ~name:"agent_core-runpod_mtp.qwen"
      ~provider_cfg:(provider_cfg ())
      ~system_prompt:""
      ~tools:[ tool ]
  in
  Eio_main.run (fun env ->
      let agent =
        Runtime_agent_context.create_agent
          ~net:(Eio.Stdenv.net env)
          ~config
          ()
      in
      let agent_config = (Agent_core.Agent.state agent).config in
      check
        (option string)
        "tool_choice remains unset"
        None
        (Option.map Agent_core.Types.show_tool_choice agent_config.tool_choice))

let fresh_loopback_port () =
  let socket = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt socket Unix.SO_REUSEADDR true;
  Unix.bind socket (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  let port =
    match Unix.getsockname socket with
    | Unix.ADDR_INET (_, port) -> port
    | _ -> fail "loopback socket did not expose a TCP port"
  in
  Unix.close socket;
  port

(* Exercise the catalog-owned wire choice through the runtime TOML and real
   HTTP dispatch. No synthetic capability override or custom transport may
   bypass the provider-qualified model row or select a codec for this test.
   Explicit sampling values must survive binding and then be omitted by the
   catalog-owned wire policy. The loopback responses prove local wire/parser
   behavior, not account access or acceptance by OpenAI. *)
let test_setup_responses_http_dispatch () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let port = fresh_loopback_port () in
  let observed = ref None in
  let handler _ request body =
    let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) |> Yojson.Safe.from_string in
    observed := Some (Uri.path (Cohttp.Request.uri request), body);
    Cohttp_eio.Server.respond_string ~status:`OK
      ~body:{|{"id":"setup-response","model":"fixture-model","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":1,"output_tokens":1}}|} () in
  let socket = Eio.Net.listen net ~sw ~backlog:4 ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port)) in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket (Cohttp_eio.Server.make ~callback:handler ()) ~on_error:raise);
  let credential = Filename.temp_file "masc-setup-surface-" ".key" in
  Out_channel.with_open_bin credential (fun out -> output_string out "fixture-only-key");
  Unix.chmod credential 0o600;
  Eio.Switch.on_release sw (fun () -> Sys.remove credential);
  List.iter (fun request_path ->
    let spec = Runtime_setup_spec.of_json (`Assoc [
      "choice", `String "openai_compatible"; "model", `String "fixture-model";
      "max_context", `Int 8192; "tools", `Bool true; "streaming", `Bool false;
      "endpoint", `String (Printf.sprintf "http://127.0.0.1:%d/v1" port);
      "request_path", `String request_path; "credential_file", `String credential]) |> Result.get_ok in
    let rendered = Runtime_setup_spec.render spec in
    let runtime = Runtime_toml.parse_string rendered.runtime_toml |> Result.get_ok in
    let config = provider_config_for_binding runtime (List.hd runtime.bindings) |> Result.get_ok in
    let response = (Llm_provider.Complete.complete ~sw ~net ~config
        ~messages:[Llm_provider.Types.make_message ~role:Llm_provider.Types.User [Llm_provider.Types.Text "Reply ok."]] ()).Llm_provider.Completion_outcome.result in
    (match response with
     | Ok response -> check string "Responses envelope decoded" "setup-response" response.id
     | Error _ -> fail "setup-generated Responses request failed");
    let path, body = Option.get !observed in
    check string "actual request path" "/v1/responses" path;
    let open Yojson.Safe.Util in
    check int "actual Responses input envelope" 1 (body |> member "input" |> to_list |> List.length);
    check bool "chat envelope absent" true (body |> member "messages" = `Null))
    ["/responses"; "/v1/responses"]

let test_openai_responses_round_trip_through_runtime_toml () =
  let module Provider = Llm_provider.Provider_config in
  let module Types = Llm_provider.Types in
  let module Effort = Llm_provider.Reasoning_effort in
  let module Json = Yojson.Safe.Util in
  let catalog =
    match Llm_provider.Model_catalog.load_default () with
    | Ok catalog -> catalog
    | Error message -> failf "embedded catalog failed: %s" message
  in
  let parameters =
    `Assoc
      [ "type", `String "object"
      ; "properties", `Assoc [ "query", `Assoc [ "type", `String "string" ] ]
      ; "required", `List [ `String "query" ]
      ; "additionalProperties", `Bool false
      ]
  in
  let tool =
    `Assoc
      [ "name", `String "lookup_record"
      ; "description", `String "Look up the requested record."
      ; "input_schema", parameters
      ]
  in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () ->
    Llm_provider.Catalog_snapshot.publish previous_catalog);
  (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)) ~providers:(None)));
  let net = Eio.Stdenv.net env in
  let port = fresh_loopback_port () in
  let requests = ref [] in
  let handler _conn request body =
    let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    let path = Cohttp.Request.uri request |> Uri.path in
    let body = Yojson.Safe.from_string body in
    requests := (path, body) :: !requests;
    if String.equal path "/v1/responses" then
      let model = Json.member "model" body |> Yojson.Safe.to_string in
      let response =
        Printf.sprintf
          {|{"id":"response-fixture","model":%s,"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Checking the record."}]},{"type":"function_call","id":"item-distinct-from-call-id","call_id":"call-fixture","name":"lookup_record","arguments":"{\"query\":\"fixture\"}"}],"usage":{"input_tokens":17,"output_tokens":9}}|}
          model
      in
      Cohttp_eio.Server.respond_string ~status:`OK ~body:response ()
    else
      Cohttp_eio.Server.respond_string ~status:`Not_found
        ~body:{|{"error":"unexpected provider path"}|} ()
  in
  let socket =
    Eio.Net.listen net ~sw ~backlog:4 ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:raise);
  List.iter
    (fun (model_id, suffix) ->
       let provider_id = "openai-responses" in
       let toml =
         Printf.sprintf
           {|
[runtime]
default = "main"
[providers.%s]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d%s"
[providers.%s.credentials]
type = "inline"
value = "local-fixture-key"
[runtime.orders.main]
steps = [{ service = "%s", model = "%s", effort = "high", temperature = 0.3, top-p = 0.8 }]
|}
           provider_id port suffix provider_id provider_id model_id
       in
       let runtime =
         match Runtime_toml.parse_string toml with
         | Ok runtime -> runtime
         | Error errors ->
           failf "runtime TOML failed: %s"
             (String.concat "; "
                (List.map (fun (error : Runtime_toml.parse_error) ->
                   error.path ^ ": " ^ error.message) errors))
       in
       let config =
         match runtime.bindings with
         | [ binding ] ->
           (match execution_for_binding runtime binding with
            | Ok (Runtime_execution.Agent_core sealed) -> Masc_test_deps.api_config sealed
            | Ok (Runtime_execution.Codex_app_server _
                 | Runtime_execution.Claude_code _
                 | Runtime_execution.Acp _) ->
              fail "HTTP binding selected an official client"
            | Error message -> failf "binding failed: %s" message)
         | _ -> fail "expected one declared binding"
       in
       check (option string) "provider qualifier survives binding"
         (Some provider_id) config.provider_id;
       check string "the step's model survives binding" model_id config.model_id;
       check (option (float 0.0001)) "explicit temperature survives binding"
         (Some 0.3) config.temperature;
       check (option (float 0.0001)) "explicit top_p survives binding"
         (Some 0.8) config.top_p;
       check bool "no synthetic capability override" true
         (Option.is_none config.model_capabilities_override);
       (* This public accessor uses Some config.kind and disables bare-model
          fallback for declared provider IDs, exactly as completion does. *)
       let capabilities =
         match Provider.capabilities_for_config_model config with
         | Some capabilities -> capabilities
         | None -> fail "declared provider/model has no capabilities"
       in
       check bool "provider-qualified model admits high reasoning" true
         (match capabilities.accepted_reasoning_efforts with
          | Some efforts -> List.mem Effort.High efforts
          | None -> false);
       check bool "TOML preserves the exact requested effort" true
         (config.reasoning_effort = Some Effort.High);
       (match Provider.validate_reasoning_effort_request_typed config with
        | Ok () -> ()
        | Error rejection ->
          fail (Provider.reasoning_effort_request_rejection_to_message rejection));
       let response =
         match (Llm_provider.Complete.complete ~sw ~net ~config ~tools:[ tool ]
                 ~messages:[ Types.make_message ~role:Types.User [ Types.Text "Find fixture." ] ] ()).Llm_provider.Completion_outcome.result with
         | Ok response -> response
         | Error error ->
           fail
             (Agent_core.Provider_failure_attribution.core_error_of_http_error error
              |> Agent_core.Error.to_string)
       in
       check string "response model parsed" model_id response.model;
       check string "Responses envelope parsed" "response-fixture" response.id;
       check bool "tool use stop is parsed" true
         (response.stop_reason = Types.StopToolUse);
       (match response.content with
        | [ Types.Text "Checking the record."
          ; Types.ToolUse { id; name; input } ] ->
          check string "call_id, not Responses item id" "call-fixture" id;
          check string "tool name parsed" "lookup_record" name;
          check string "tool arguments parsed" "fixture"
            Json.(input |> member "query" |> to_string)
        | _ -> fail "surface response lost text or the typed function call");
       (match response.usage with
        | Some usage ->
          check int "input usage parsed" 17 usage.input_tokens;
          check int "output usage parsed" 9 usage.output_tokens
        | None -> fail "surface response lost usage");
       let path, body =
         match !requests with
         | [ request ] -> request
         | _ -> fail "each completion must dispatch exactly one local HTTP request"
       in
       requests := [];
       check string "actual path has one v1 segment" "/v1/responses" path;
       check string "requested reasoning effort reaches Responses" "high"
         Json.(body |> member "reasoning" |> member "effort" |> to_string);
       check string "wire model remains exact" model_id
         Json.(body |> member "model" |> to_string);
       (match body with
        | `Assoc fields ->
          List.iter
            (fun field ->
               check bool (field ^ " is omitted rather than sent as null")
                 false (List.mem_assoc field fields))
            [ "temperature"; "top_p" ]
        | _ -> fail "Responses request is not an object");
       check int "one input message" 1
         Json.(body |> member "input" |> to_list |> List.length);
       check bool "Chat input envelope absent" true (Json.member "messages" body = `Null);
       check bool "Chat reasoning field absent" true (Json.member "reasoning_effort" body = `Null);
       let function_json =
         match Json.(body |> member "tools" |> to_list) with
         | [ tool ] -> tool
         | _ -> fail "expected one function tool"
       in
       check string "wire tool type" "function"
         Json.(function_json |> member "type" |> to_string);
       check bool "Chat function wrapper absent" true
         (Json.member "function" function_json = `Null);
       check string "function schema name" "lookup_record"
         Json.(function_json |> member "name" |> to_string);
       check string "function description" "Look up the requested record."
         Json.(function_json |> member "description" |> to_string);
       check bool "function parameter schema preserved" true
         (Json.member "parameters" function_json = parameters))
    [ "gpt-5.6-luna", ""
    ; "gpt-5.6-luna", "/v1"
    ; "gpt-6-astra", ""
    ; "gpt-6-astra", "/v1"
    ]

let with_native_count_server f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let port = fresh_loopback_port () in
  let paths = ref [] in
  let handler _conn request body =
    let _body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    let path = Cohttp.Request.uri request |> Uri.path in
    paths := path :: !paths;
    if String.equal path "/v1/messages/count_tokens"
    then Cohttp_eio.Server.respond_string ~status:`OK ~body:{|{"input_tokens":500}|} ()
    else
      Cohttp_eio.Server.respond_string
        ~status:`Internal_server_error
        ~body:{|{"error":"completion must not be dispatched"}|}
        ()
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:4
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  let base_url = Printf.sprintf "http://127.0.0.1:%d" port in
  let result = f ~sw ~net ~base_url in
  result, List.rev !paths

let with_native_projection_server f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let port = fresh_loopback_port () in
  let requests = ref [] in
  let handler _conn request body =
    let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    let path = Cohttp.Request.uri request |> Uri.path in
    requests := (path, body) :: !requests;
    if String.equal path "/v1/messages/count_tokens"
    then Cohttp_eio.Server.respond_string ~status:`OK ~body:{|{"input_tokens":64}|} ()
    else if String.equal path "/v1/messages"
    then
      Cohttp_eio.Server.respond_string
        ~status:`OK
        ~body:
          {|{"id":"msg-projection","type":"message","role":"assistant","content":[{"type":"text","text":"ok"}],"model":"context-fit-fixture","stop_reason":"end_turn","stop_sequence":null,"usage":{"input_tokens":64,"output_tokens":1}}|}
        ()
    else
      Cohttp_eio.Server.respond_string
        ~status:`Not_found
        ~body:{|{"error":"unexpected path"}|}
        ()
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:4
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  let base_url = Printf.sprintf "http://127.0.0.1:%d" port in
  let result = f ~sw ~net ~base_url in
  result, List.rev !requests

let context_fit_provider_config base_url =
  Llm_provider.Provider_config.make
    ~kind:Llm_provider.Provider_config.Anthropic
    ~model_id:"context-fit-fixture"
    ~base_url
    ~api_key:"test-key"
    ~headers:[ "Content-Type", "application/json"; "anthropic-version", "2023-06-01" ]
    ~request_path:"/v1/messages"
    ~max_tokens:64
    ~max_context:512
    ~temperature:0.2
    ()

let context_fit_runtime_config base_url =
  Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
    ~name:"context-fit-fixture"
    ~provider_cfg:(context_fit_provider_config base_url)
    ~system_prompt:"Count the exact provider request before dispatch."
    ~tools:[]

let context_fit_checkpoint () =
  { provider_binding = None; Agent_core.Checkpoint.version = Agent_core.Checkpoint.checkpoint_version
  ; session_id = "context-fit-session"
  ; agent_name = "context-fit-fixture"
  ; model = "context-fit-fixture"
  ; system_prompt = Some "stale"
  ; messages = []
  ; usage = Agent_core.Types.empty_usage
  ; turn_count = 3
  ; created_at = 0.0
  ; tools = []
  ; tool_choice = None
  ; disable_parallel_tool_use = false
  ; temperature = None
  ; top_p = None
  ; top_k = None
  ; min_p = None
  ; reasoning_effort = None
  ; enable_thinking = None
  ; preserve_thinking = None
  ; response_format = Agent_core.Types.Off
  ; cache_system_prompt = false
  ; context = Agent_core.Context.create_sync ()
  ; pending_input = None
  ; working_context = None
  }

let check_context_fit_overflow = function
  | Error (Agent_core.Error.Api (Agent_core.Retry.ContextOverflow { limit = Some 512; _ })) ->
    ()
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok _ -> fail "overflowed request must not reach completion dispatch"

let test_runtime_agent_fresh_build_enforces_native_context_fit () =
  let (), paths =
    with_native_count_server
    @@ fun ~sw ~net ~base_url ->
    let config = context_fit_runtime_config base_url in
    let agent =
      match Runtime_agent.build ~sw ~net ~config with
      | Ok agent -> agent
      | Error error -> fail (Agent_core.Error.to_string error)
    in
    ( Agent_core.Agent.run ~sw agent "overflow" |> check_context_fit_overflow)
  in
  check (list string) "fresh request paths" [ "/v1/messages/count_tokens" ] paths

let test_runtime_agent_resume_enforces_native_context_fit () =
  let (), paths =
    with_native_count_server
    @@ fun ~sw ~net ~base_url ->
    let config = context_fit_runtime_config base_url in
    let agent =
      match
        Runtime_agent.resume_from_checkpoint
          ~sw
          ~net
          ~config
          ~checkpoint:(context_fit_checkpoint ())
      with
      | Ok agent -> agent
      | Error error -> fail (Agent_core.Error.to_string error)
    in
    ( Agent_core.Agent.run ~sw agent "overflow" |> check_context_fit_overflow)
  in
  check (list string) "resumed request paths" [ "/v1/messages/count_tokens" ] paths

(* Capture the native HTTP body after runtime admission and serialization.
   Both observed failover targets use Chat Completions, including the
   OpenAI-compatible Kimi runtime. These fixtures prove local wire behavior;
   they do not claim acceptance by a remote provider. *)
let with_native_source_change_server f =
  let module Json = Yojson.Safe.Util in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let port = fresh_loopback_port () in
  let requests = ref [] in
  let handler _conn request body =
    let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all)
      |> Yojson.Safe.from_string in
    let path = Cohttp.Request.uri request |> Uri.path in
    if not (String.equal path "/v1/chat/completions") then
      Cohttp_eio.Server.respond_string ~status:`Not_found
        ~body:{|{"error":"unexpected source-change fixture path"}|} ()
    else
      let tool_turn = List.is_empty !requests in
      requests := (path, body) :: !requests;
      let model = Json.member "model" body in
      let stop = if tool_turn then "tool_calls" else "stop" in
      let content = if tool_turn then "target-visible-answer" else "continued" in
      let call_fields = if tool_turn then
          [ "reasoning_content", `String "target-private-reasoning"
          ; "tool_calls", `List [ `Assoc
              [ "id", `String "fresh-call"; "type", `String "function"
              ; "function", `Assoc
                  [ "name", `String "inspect"; "arguments", `String "{}" ] ] ] ]
        else [] in
      let fields =
        [ "role", `String "assistant"; "content", `String content ] @ call_fields in
      if Json.member "stream" body = `Bool true then
        let frame delta finish_reason =
          "data: " ^ Yojson.Safe.to_string (`Assoc
            [ "id", `String "source-change"; "model", model
            ; "object", `String "chat.completion.chunk"
            ; "choices", `List [ `Assoc
                [ "index", `Int 0; "delta", `Assoc delta
                ; "finish_reason", finish_reason ] ] ]) ^ "\n\n" in
        let delta = List.map (function
          | "tool_calls", `List calls ->
            "tool_calls", `List (List.map (function
              | `Assoc fields -> `Assoc (("index", `Int 0) :: fields)
              | value -> value) calls)
          | field -> field) fields in
        Cohttp_eio.Server.respond_string ~status:`OK
          ~headers:(Cohttp.Header.of_list [ "content-type", "text/event-stream" ])
          ~body:(frame delta `Null ^ frame [] (`String stop) ^ "data: [DONE]\n\n") ()
      else
        Cohttp_eio.Server.respond_string ~status:`OK
          ~headers:(Cohttp.Header.of_list [ "content-type", "application/json" ])
          ~body:(Yojson.Safe.to_string (`Assoc
            [ "id", `String "source-change"; "model", model
            ; "object", `String "chat.completion"
            ; "choices", `List [ `Assoc
                [ "index", `Int 0; "message", `Assoc fields
                ; "finish_reason", `String stop ] ] ])) ()
  in
  let socket = Eio.Net.listen net ~sw ~backlog:4 ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port)) in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  let base_url = Printf.sprintf "http://127.0.0.1:%d" port in
  let result = f ~sw ~net ~base_url in
  result, List.rev !requests

let test_runtime_source_change_preserves_history () =
  let module Json = Yojson.Safe.Util in
  let module Types = Agent_core.Types in
  let module Provider = Llm_provider.Provider_config in
  let module Caps = Llm_provider.Capabilities in
  let source_for config =
    match Llm_provider.Reasoning_dialect.reasoning_source_for_provider_config config with
    | Ok source -> source
    | Error detail -> fail detail in
  let has_call id message =
    Json.member "role" message = `String "assistant"
    && (match Json.member "tool_calls" message with
        | `List calls -> List.exists (fun call ->
            Json.member "id" call = `String id
            && Json.(call |> member "function" |> member "name") = `String "inspect"
            && Json.(call |> member "function" |> member "arguments") = `String "{}") calls
        | _ -> false) in
  let has_result id content message =
    Json.member "role" message = `String "tool"
    && Json.member "tool_call_id" message = `String id
    && Json.member "content" message = `String content in
  List.iter (fun (model_id, replay_override, replay_fresh_reasoning) ->
    List.iter (fun resume ->
      List.iter (fun stream ->
        let (), requests = with_native_source_change_server
          @@ fun ~sw ~net ~base_url ->
          let original = Provider.make ~kind:Provider.Glm
              ~model_id:"glm-5.3-flash" ~base_url:(base_url ^ "/glm-source")
              ~model_capabilities_override:
                { Caps.glm_capabilities with reasoning_replay_override = Force_no_replay }
              () in
          let source = source_for original in
          check bool "persisted GLM source has No_replay" true
            (source.replay_contract.replay_policy = Llm_provider.Reasoning_replay_contract.No_replay);
          let foreign =
            { (Types.assistant_msg "foreign-visible-answer") with
              content =
                [ Types.Thinking { content = "foreign-private-reasoning"; signature = None }
                ; Types.Text "foreign-visible-answer"
                ; Types.ToolUse { id = "settled-call"; name = "inspect"; input = `Assoc [] } ]
            ; metadata = Types.Reasoning_source.metadata source } in
          let settled = Types.tool_result_msg ~tool_use_id:"settled-call"
              ~content:"settled-result" () in
          let checkpoint =
            { (context_fit_checkpoint ()) with model = original.model_id
            ; provider_binding = Some source
            ; messages = [ Types.user_msg "persisted question"; foreign; settled ] } in
          let before = Agent_core.Checkpoint.to_json checkpoint in
          (* Exercise the durable codec before the MASC resume entry point. *)
          let checkpoint = match Agent_core.Checkpoint.of_json before with
            | Ok checkpoint -> checkpoint
            | Error error -> fail (Agent_core.Error.to_string error) in
          let caps =
            { Caps.openai_compat_chat_capabilities with supports_reasoning = true
            ; reasoning_streaming_format = Delta_reasoning_field "reasoning_content"
            ; reasoning_replay_override = replay_override } in
          let target = Provider.make ~kind:Provider.OpenAI_compat ~model_id ~base_url
              ~request_path:"/v1/chat/completions" ~model_capabilities_override:caps
              ~max_tokens:64 () in
          let effects = ref 0 in
          let tool = Agent_core.Tool.create ~name:"inspect" ~description:"Inspect"
              ~parameters:[] (fun _ ->
                incr effects;
                Ok { Types.content = "fresh-result"; content_blocks = None; _meta = None }) in
          let config =
            { (Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ()) ~name:"source-change" ~provider_cfg:target
                 ~system_prompt:"continue" ~tools:[ tool ]) with
              initial_messages = checkpoint.messages } in
          let agent = match
            (if resume then Runtime_agent.resume_from_checkpoint ~sw ~net ~config ~checkpoint
             else Runtime_agent.build ~sw ~net ~config) with
            | Ok agent -> agent
            | Error error -> fail (Agent_core.Error.to_string error) in
          (
            let result = if stream then
                Agent_core.Agent.run_stream ~sw ~on_event:ignore agent "new query"
              else Agent_core.Agent.run ~sw agent "new query" in
            (match result with
             | Ok response -> check bool "target finishes the fresh tool round" true
                 (response.stop_reason = Types.EndTurn)
             | Error error -> fail (Agent_core.Error.to_string error));
            check int "only the fresh tool executes" 1 !effects;
            let messages = (Agent_core.Agent.state agent).messages in
            check bool "canonical foreign history and settled effect remain exact" true
              (List.take (List.length checkpoint.messages) messages = checkpoint.messages);
            check bool "target reasoning remains canonical even under No_replay" true
              (List.exists (fun (message : Types.message) ->
                List.mem (Types.Thinking
                  { content = "target-private-reasoning"; signature = None }) message.content)
                messages);
            let continued = Agent_core.Agent.checkpoint agent in
            check bool "continued checkpoint carries the target binding" true
              (match continued.provider_binding with
               | Some actual -> Types.Reasoning_source.equal (source_for target) actual
               | None -> false);
            check bool "continued checkpoint retains the foreign source artifact" true
              (List.mem foreign continued.messages));
          check bool "original checkpoint is unmodified" true
            (before = Agent_core.Checkpoint.to_json checkpoint)
        in
        let first, second = match requests with
          | [ (first_path, first); (second_path, second) ] ->
            check (list string) "native requests use Chat Completions"
              [ "/v1/chat/completions"; "/v1/chat/completions" ] [ first_path; second_path ];
            first, second
          | _ -> failf "%s resume=%b stream=%b: expected two native completions, got %d"
              model_id resume stream (List.length requests) in
        List.iter (fun body ->
          check string "target API name reaches actual HTTP body" model_id
            Json.(body |> member "model" |> to_string);
          check bool "sync and streaming use their actual native wire modes" stream
            (Json.member "stream" body = `Bool true);
          let tools = Json.(body |> member "tools" |> to_list) in
          check (list string) "configured tool reaches native wire" [ "inspect" ]
            (List.map (fun tool -> Json.(tool |> member "function" |> member "name" |> to_string)) tools);
          let messages = Json.(body |> member "messages" |> to_list) in
          check bool "historical visible answer reaches native wire" true
            (List.exists (fun message -> Json.member "content" message =
                `String "foreign-visible-answer") messages);
          check bool "settled tool call reaches native wire" true
            (List.exists (has_call "settled-call") messages);
          check bool "settled tool result reaches native wire" true
            (List.exists (has_result "settled-call" "settled-result") messages);
          check bool "foreign reasoning is excluded from every native request" true
            (List.for_all (fun message -> Json.member "reasoning_content" message <>
                `String "foreign-private-reasoning") messages)
        ) [ first; second ];
        let first_messages = Json.(first |> member "messages" |> to_list) in
        check bool "old turn reasoning is absent on the initial failover request" true
          (List.for_all (fun message -> Json.member "reasoning_content" message = `Null)
             first_messages);
        let second_messages = Json.(second |> member "messages" |> to_list) in
        check bool "fresh tool call reaches follow-up HTTP request" true
          (List.exists (has_call "fresh-call") second_messages);
        check bool "fresh tool result reaches follow-up HTTP request" true
          (List.exists (has_result "fresh-call" "fresh-result") second_messages);
        check bool "target contract controls fresh tool reasoning replay" replay_fresh_reasoning
          (List.exists (fun message -> has_call "fresh-call" message
              && Json.member "reasoning_content" message = `String "target-private-reasoning")
             second_messages)
      ) [ false; true ]
    ) [ false; true ]
  ) [ "deepseek-v4.1-flash", Caps.Force_latest_user_turn_tool_calls, true
    ; "kimi-k3.1-pro", Caps.Force_no_replay, false ]

let test_runtime_trimmed_reasoning_boundary () =
  let module Types = Agent_core.Types in
  let module Provider = Llm_provider.Provider_config in
  let module Caps = Llm_provider.Capabilities in
  let module Window = Runtime_model_input_tail_window in
  let source_for config =
    match Llm_provider.Reasoning_dialect.reasoning_source_for_provider_config config with
    | Ok source -> source
    | Error detail -> fail detail in
  List.iter (fun (foreign_source, no_replay, new_query) ->
    List.iter (fun resume ->
      List.iter (fun stream ->
        let blocked = foreign_source && not no_replay && not new_query in
        let (), requests = with_native_source_change_server
          @@ fun ~sw ~net ~base_url ->
          let caps =
            { Caps.openai_compat_chat_capabilities with supports_reasoning = true
            ; reasoning_streaming_format = Delta_reasoning_field "reasoning_content"
            ; reasoning_replay_override =
                if no_replay then Force_no_replay else Force_latest_user_turn_tool_calls } in
          let target = Provider.make ~kind:Provider.OpenAI_compat
              ~model_id:"trimmed-target" ~base_url ~request_path:"/v1/chat/completions"
              ~model_capabilities_override:caps ~max_tokens:64 () in
          let original = if foreign_source then
              Provider.make ~kind:Provider.Glm ~model_id:"glm-5.3-flash"
                ~base_url:(base_url ^ "/source") ()
            else target in
          let source = source_for original in
          let retained =
            { (Types.assistant_msg "retained-answer") with
              content =
                [ Types.Thinking { content = "retained-reasoning"; signature = None }
                ; Types.Text "retained-answer"
                ; Types.ToolUse { id = "settled-call"; name = "inspect"; input = `Assoc [] } ]
            ; metadata = Types.Reasoning_source.metadata source } in
          let settled = Types.tool_result_msg ~tool_use_id:"settled-call"
              ~content:"settled-result" () in
          let checkpoint =
            { (context_fit_checkpoint ()) with model = original.model_id
            ; provider_binding = Some source
            ; messages = [ Types.user_msg "original caller"; retained; settled ] } in
          let before = Agent_core.Checkpoint.to_json checkpoint in
          let projection_calls = ref 0 in
          let project messages =
            incr projection_calls;
            let projection, _ = Window.project_from_atom ~first_message:0 ~first_atom:1
                ~measure_message_bytes:(fun message ->
                  Agent_core.Checkpoint.message_to_json message
                  |> Yojson.Safe.to_string |> String.length) messages in
            check bool "actual tail window inserts only a control preamble" true
              (match projection.messages with
               | preamble :: _ -> Window.is_synthetic_preamble preamble
               | [] -> false);
            check bool "retained call/result atom survives the actual cut" true
              (List.mem retained projection.messages && List.mem settled projection.messages);
            check bool "only a genuine new query supplies caller-boundary evidence" new_query
              (List.exists (fun (message : Types.message) ->
                message.role = Types.User && message.origin = Types.Conversation)
                projection.messages);
            (* The window cuts history; the request carries its wire form. *)
            Agent_core.History.to_wire_messages (Agent_core.History.Memory_store.create ())
              projection.messages
            |> Result.map Agent_core.Agent.one_request
            |> Result.map_error (fun error -> Agent_core.Error.Media error) in
          let effects = ref 0 in
          let tool = Agent_core.Tool.create ~name:"inspect" ~description:"Inspect"
              ~parameters:[] (fun _ ->
                incr effects;
                Ok { Types.content = "fresh-result"; content_blocks = None; _meta = None }) in
          let config =
            { (Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ()) ~name:"trimmed-source-change" ~provider_cfg:target
                 ~system_prompt:"continue" ~tools:[tool]) with
              initial_messages = checkpoint.messages; model_input_projection = Some project } in
          let agent = match
            (if resume then Runtime_agent.resume_from_checkpoint ~sw ~net ~config ~checkpoint
             else Runtime_agent.build ~sw ~net ~config) with
            | Ok agent -> agent
            | Error error -> fail (Agent_core.Error.to_string error) in
          (
            let api_strategy = if stream then
                Agent_core.Agent.Stream {on_event=ignore; on_telemetry=None}
              else Agent_core.Agent.Sync in
            let result = if new_query then
                Agent_core.Agent.Advanced.run_blocks ~sw ~api_strategy
                  ~on_tool_boundary:(fun _ -> Agent_core.Agent.Advanced.Continue)
                  agent [Types.Text "new caller query"]
              else Agent_core.Agent.Advanced.continue ~sw ~api_strategy
                ~on_tool_boundary:(fun _ -> Agent_core.Agent.Advanced.Continue) agent in
            (match blocked, result with
             | true, Error (Agent_core.Error.Api (Llm_provider.Retry.InvalidRequest
                 {reason=Llm_provider.Retry.Attempt_rejected;_})) -> ()
             | false, Ok (Agent_core.Agent.Advanced.Completed _) -> ()
             | _, Error error -> fail (Agent_core.Error.to_string error)
             | _, Ok (Agent_core.Agent.Advanced.Completed _
                     | Agent_core.Agent.Advanced.Yielded _
                     | Agent_core.Agent.Advanced.Terminal_tool_completed _) ->
               fail "unexpected trimmed-history continuation outcome");
            check int "actual projection runs before every admitted dispatch"
              (if blocked then 1 else 2) !projection_calls;
            check int "historical effects never rerun; only an admitted fresh tool executes"
              (if blocked then 0 else 1) !effects;
            check bool "canonical history preserves its original caller and exact exchange" true
              (List.take (List.length checkpoint.messages)
                (Agent_core.Agent.state agent).messages = checkpoint.messages));
          check bool "source checkpoint survives projected continuation unchanged" true
            (before = Agent_core.Checkpoint.to_json checkpoint)
        in
        check int "foreign mandatory replay is refused before native HTTP"
          (if blocked then 0 else 2) (List.length requests);
        match requests with
        | [] -> ()
        | (_, first) :: _ ->
          let open Yojson.Safe.Util in
          check bool "compatible retained tool reasoning survives the cut on native wire"
            (not foreign_source && not no_replay && not new_query)
            (first |> member "messages" |> to_list |> List.exists (fun message ->
              member "reasoning_content" message = `String "retained-reasoning"))
      ) [false;true]
    ) [false;true]
  ) [true,false,false; false,false,false; true,true,false; true,false,true]

let projection_messages marker messages =
  let project_block = function
    | Agent_core.Types.Text _ -> Agent_core.Types.Text marker
    | block -> block
  in
  List.map
    (fun (message : Agent_core.Types.message) ->
      { message with content = List.map project_block message.content })
    messages

let run_projection_case ~resume =
  let canonical_marker = "canonical-unprojected-message" in
  let projected_marker = "projected-provider-message" in
  let projection_calls = ref 0 in
  let (), requests =
    with_native_projection_server
    @@ fun ~sw ~net ~base_url ->
    let config =
      { (context_fit_runtime_config base_url) with
        model_input_projection =
          Some
            (fun messages ->
               incr projection_calls;
               Agent_core.History.to_wire_messages (Agent_core.History.Memory_store.create ())
                 (projection_messages projected_marker messages)
               |> Result.map Agent_core.Agent.one_request
               |> Result.map_error (fun error -> Agent_core.Error.Media error))
      }
    in
    let agent =
      if resume
      then
        Runtime_agent.resume_from_checkpoint
          ~sw
          ~net
          ~config
          ~checkpoint:(context_fit_checkpoint ())
      else Runtime_agent.build ~sw ~net ~config
    in
    let agent =
      match agent with
      | Ok agent -> agent
      | Error error -> fail (Agent_core.Error.to_string error)
    in
    (
         match Agent_core.Agent.run ~sw agent canonical_marker with
         | Ok _ -> ()
         | Error error -> fail (Agent_core.Error.to_string error))
  in
  check int "projection executes once" 1 !projection_calls;
  check
    (list string)
    "measurement and completion both execute"
    [ "/v1/messages/count_tokens"; "/v1/messages" ]
    (List.map fst requests);
  List.iter
    (fun (path, body) ->
       check bool (path ^ " sees projected input") true
         (String_util.contains_substring body projected_marker);
       check bool (path ^ " excludes canonical input") false
         (String_util.contains_substring body canonical_marker))
    requests

let test_runtime_agent_fresh_projection_precedes_measurement () =
  run_projection_case ~resume:false

let test_runtime_agent_resume_projection_precedes_measurement () =
  run_projection_case ~resume:true

let run_pre_dispatch_serialization_observer_case ~resume =
  let observed_body_bytes = ref [] in
  let (), requests =
    with_native_projection_server
    @@ fun ~sw ~net ~base_url ->
    let config =
      { (context_fit_runtime_config base_url) with
        pre_dispatch_serialization_observer =
          Some
            (fun observation ->
               observed_body_bytes :=
                 observation.Llm_provider.Request_wire_observer.body_bytes
                 :: !observed_body_bytes;
               Ok ())
      }
    in
    let agent =
      if resume
      then
        Runtime_agent.resume_from_checkpoint
          ~sw
          ~net
          ~config
          ~checkpoint:(context_fit_checkpoint ())
      else Runtime_agent.build ~sw ~net ~config
    in
    let agent =
      match agent with
      | Ok agent -> agent
      | Error error -> fail (Agent_core.Error.to_string error)
    in
    (
         match Agent_core.Agent.run ~sw agent "observe exact request bytes" with
         | Ok _ -> ()
         | Error error -> fail (Agent_core.Error.to_string error))
  in
  let completion_body = List.assoc "/v1/messages" requests in
  check
    (list int)
    "observer receives the exact dispatched body size once"
    [ String.length completion_body ]
    (List.rev !observed_body_bytes)

let test_runtime_agent_fresh_observes_pre_dispatch_serialization () =
  run_pre_dispatch_serialization_observer_case ~resume:false

let test_runtime_agent_resume_observes_pre_dispatch_serialization () =
  run_pre_dispatch_serialization_observer_case ~resume:true

(* Agent Core contract §4.6: a configured stream-idle deadline with no resolvable clock
   must fail loudly rather than silently disarm the only I2-legitimate
   streaming timeout. *)
let test_clock_failfast_returns_typed_error_when_idle_set_without_clock () =
  match
    Runtime_agent.For_testing.decide_clock_for_idle
      ~stream_idle_timeout_s:(Some 120.0)
      ~first_event_timeout_s:None
      ~clock:None
  with
  | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; detail })) ->
    check string "field" "stream_idle_timeout_s" field;
    check
      bool
      "message identifies the configured idle deadline with no clock"
      true
      (String.starts_with
         ~prefix:"runtime_agent: stream_idle_timeout_s configured"
         detail)
  | Error err ->
    fail
      (Printf.sprintf
         "expected InvalidConfig stream_idle_timeout_s, got %s"
         (Agent_core.Error.to_string err))
  | Ok _ -> fail "expected typed error when idle is configured but no clock resolves"

let test_clock_failfast_opt_out_when_no_idle_no_clock () =
  (* Legitimate opt-out: no streaming deadline + no clock stays None, no raise. *)
  let clock =
    Runtime_agent.For_testing.decide_clock_for_idle
      ~stream_idle_timeout_s:None
      ~first_event_timeout_s:None
      ~clock:None
  in
  check bool "no idle + no clock -> None" true
    (match clock with
     | Ok None -> true
     | Ok (Some _) | Error _ -> false)

(* RFC-AC-037: the first-event (TTFT/prefill) bound has the same clock
   dependency as the idle bound — configured without a resolvable clock it
   must fail loudly, naming its own knob. *)
let test_clock_failfast_returns_typed_error_when_first_event_set_without_clock () =
  match
    Runtime_agent.For_testing.decide_clock_for_idle
      ~stream_idle_timeout_s:None
      ~first_event_timeout_s:(Some 600.0)
      ~clock:None
  with
  | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; detail })) ->
    check string "field" "first_event_timeout_s" field;
    check
      bool
      "message identifies the configured first-event deadline with no clock"
      true
      (String.starts_with
         ~prefix:"runtime_agent: first_event_timeout_s configured"
         detail)
  | Error err ->
    fail
      (Printf.sprintf
         "expected InvalidConfig first_event_timeout_s, got %s"
         (Agent_core.Error.to_string err))
  | Ok _ ->
    fail "expected typed error when first-event is configured but no clock resolves"

let test_clock_failfast_names_idle_when_both_deadlines_set () =
  (* Both knobs configured: the error names the idle knob (its arm is
     checked first); the point pinned here is that SOME typed error fires,
     not a silent disarm. *)
  match
    Runtime_agent.For_testing.decide_clock_for_idle
      ~stream_idle_timeout_s:(Some 120.0)
      ~first_event_timeout_s:(Some 600.0)
      ~clock:None
  with
  | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; _ })) ->
    check string "field" "stream_idle_timeout_s" field
  | Error err ->
    fail (Printf.sprintf "expected InvalidConfig, got %s" (Agent_core.Error.to_string err))
  | Ok _ -> fail "expected typed error when both deadlines set without clock"

(* The step is execution intent. The catalog still says these models can
   return several tool calls, while fresh and resumed Keeper requests can ask
   for one. Assert the actual provider bodies, not a rendered TOML spelling. *)
let parallel_policy_runtime ~provider_id ~protocol ~model_id ~policy =
  let toml = Printf.sprintf
    {|[runtime]
default = "main"
[providers.%s]
protocol = "%s"
endpoint = "http://127.0.0.1:1"
[providers.%s.credentials]
type = "inline"
value = "fixture-no-account"
[runtime.orders.main]
steps = [{ service = "%s", model = "%s", max-tokens = 4096%s }]
[runtime.services.%s.models."%s"]
tools-support = true
capabilities = { max-output-tokens = 64000 }
|} provider_id protocol provider_id provider_id model_id (and_also policy) provider_id model_id
  in
  match Runtime_toml.parse_string toml with
  | Error errors -> failf "parallel policy config failed: %s"
      (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) ->
           e.path ^ ": " ^ e.message) errors))
  | Ok cfg ->
    match cfg.bindings with
    | [ binding ] -> cfg, binding
    | _ -> fail "expected one parallel policy binding"

let test_parallel_policy_survives_fresh_resume_and_wire_serialization () =
  let module Json = Yojson.Safe.Util in
  let tool_json = `Assoc
      [ "name", `String "inspect"
      ; "description", `String "Inspect an artifact"
      ; "input_schema", `Assoc
          [ "type", `String "object"; "properties", `Assoc [] ] ]
  in
  let bodies =
    [ "claude", "messages-http", "claude-fable-5",
      (fun config -> Llm_provider.Backend_anthropic.build_request
          ~config ~messages:[] ~tools:[ tool_json ] () |> Yojson.Safe.from_string),
      (fun body -> match Json.member "tool_choice" body with
         | `Null -> `Null
         | choice -> Json.member "disable_parallel_tool_use" choice),
      `Bool true
    ; "openai-responses", "openai-compatible-http", "gpt-5.6-luna",
      (fun config -> Llm_provider.Backend_openai_responses.build_request
          ~config ~messages:[] ~tools:[ tool_json ] () |> Yojson.Safe.from_string),
      Json.member "parallel_tool_calls", `Bool false
    ]
  in
  Eio_main.run @@ fun env ->
  List.iter (fun (provider_id, protocol, model_id, body, wire_policy, disabled) ->
    List.iter (fun (policy, expected) ->
      let cfg, binding = parallel_policy_runtime ~provider_id ~protocol ~model_id ~policy in
      let provider_cfg =
        match execution_for_binding cfg binding with
        | Ok (Runtime_execution.Agent_core sealed) -> Masc_test_deps.api_config sealed
        | Ok _ -> fail "HTTP policy selected an official client"
        | Error detail -> fail detail
      in
      (match Llm_provider.Provider_config.capabilities_for_config_model provider_cfg with
       | None -> fail "parallel policy test requires a real catalog row or provider base"
       | Some caps -> check bool "catalog capability remains true" true caps.supports_parallel_tool_calls);
      let config = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
          ~name:"parallel-policy" ~provider_cfg ~system_prompt:"inspect" ~tools:[] in
      let agent = Runtime_agent_context.create_agent ~net:(Eio.Stdenv.net env) ~config () in
      let check_wire label agent_config =
        let request = Agent_core.Agent_turn.provider_config_with_agent_config
            ~config:agent_config provider_cfg |> body in
        check string (provider_id ^ " " ^ label) (Yojson.Safe.to_string
            (if expected then disabled else `Null))
          (Yojson.Safe.to_string (wire_policy request))
      in
      check_wire "fresh request" (Agent_core.Agent.state agent).config;
      let checkpoint = { (Agent_core.Agent.checkpoint agent) with
          disable_parallel_tool_use = not expected } in
      let prepared = Runtime_agent_context.prepare_resume ~config ~checkpoint ~transport:None in
      check bool "resume replaces stale checkpoint policy" expected
        prepared.patched_checkpoint.disable_parallel_tool_use;
      check_wire "resumed request" prepared.agent_config
    ) [ "", false; "disable-parallel-tool-use = true", true;
        "disable-parallel-tool-use = false", false ]
  ) bodies

let test_parallel_policy_rejects_unsupported_runtimes () =
  let cfg, binding = parallel_policy_runtime ~provider_id:"claude"
      ~protocol:"messages-http" ~model_id:"claude-fable-5"
      ~policy:"disable-parallel-tool-use = true" in
  let provider = List.hd cfg.providers in
  List.iter (fun (api_format, protocol) ->
    let provider = { provider with Runtime_schema.api_format; protocol } in
    let cfg = { cfg with Runtime_schema.providers = [ provider ] } in
    let expected = Printf.sprintf
        "binding %s declares disable-parallel-tool-use = true, but protocol %s cannot carry that request policy"
        (Runtime_schema.binding_key binding) protocol in
    let check_refusal = function
      | Error error -> check string "unsupported policy is named" expected error
      | Ok _ -> failf "%s silently accepted the parallel-disable policy" protocol in
    check_refusal (execution_for_binding cfg binding);
    check_refusal (provider_config_for_binding cfg binding)
  ) [ Runtime_schema.Claude_code_runtime, "claude-code"
    ; Codex_app_server_runtime, "codex-app-server"
    ; Ollama_api, "ollama-http"
    ; Gemini_api, "gemini-http"
    ; Vertex_gemini_api, "vertex-gemini" ]

let test_parallel_policy_wrong_type_is_rejected () =
  let toml = {|[providers.p]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
[runtime.orders.main]
steps = [{ service = "p", model = "m", disable-parallel-tool-use = "true" }]
|} in
  match Runtime_toml.parse_string toml with
  | Ok _ -> fail "string parallel policy silently loaded"
  | Error errors -> check bool "wrong-type error names the step's key" true
      (List.exists (fun (error : Runtime_toml.parse_error) ->
           String.equal error.path "runtime.orders.main.steps.1.disable-parallel-tool-use") errors)

let test_parallel_policy_requires_provider_contract () =
  List.iter (fun provider_id ->
    let cfg, binding = parallel_policy_runtime ~provider_id
        ~protocol:"openai-compatible-http" ~model_id:"glm-5.3"
        ~policy:"disable-parallel-tool-use = true" in
    let expected = Printf.sprintf
        "binding %s declares disable-parallel-tool-use = true, but provider %S has no catalog-declared parallel tool suppression contract"
        (Runtime_schema.binding_key binding) provider_id in
    let check_refusal = function
      | Error error -> check string "missing provider contract is explicit" expected error
      | Ok _ -> fail "wire compatibility silently accepted suppression" in
    check_refusal (execution_for_binding cfg binding);
    check_refusal (provider_config_for_binding cfg binding)
  ) [ "glm-coding"; "openrouter"; "unregistered-endpoint" ];
  let cfg, binding = parallel_policy_runtime ~provider_id:"claude"
      ~protocol:"messages-http" ~model_id:"claude-fable-5" ~policy:"" in
  let provider = { (List.hd cfg.providers) with Runtime_schema.id = "fixture-alias" } in
  let cfg = { cfg with Runtime_schema.providers = [ provider ] } in
  let binding = { binding with Runtime_schema.provider_id = provider.id } in
  let catalog value = Printf.sprintf {|[[providers]]
id = "fixture-provider"
aliases = ["fixture-alias"]
kind = "anthropic"
capabilities_base = "anthropic"
base_url = "https://fixture.invalid"
request_path = "/v1/messages"
auth = "none"
%s
|} value in
  List.iter (fun (declaration, supported) ->
    with_model_catalog (catalog declaration) (fun () ->
      let result = execution_for_binding cfg
          { binding with disable_parallel_tool_use = true } in
      check bool "canonical alias uses only the provider contract" supported
        (Result.is_ok result);
      check bool "no suppression request needs no contract" true
        (Result.is_ok (execution_for_binding cfg
          { binding with disable_parallel_tool_use = false })))
  ) [ "", false; "supports_parallel_tool_suppression = false", false;
      "supports_parallel_tool_suppression = true", true ];
  match Llm_provider.Model_catalog.of_toml_string ~source:"parallel-contract-type"
      (catalog "supports_parallel_tool_suppression = \"true\"") with
  | Error error -> check string "provider contract rejects a string"
      "provider entry \"fixture-provider\" field \"supports_parallel_tool_suppression\" expected bool"
      error
  | Ok _ -> fail "provider contract silently accepted a string"

(* RFC a-request-part-sits-where-its-change-rate-fits §3.1. A step declares
   the cache lifetime its requests write. The Messages wire carries it only
   where the catalog provider row documents the one-hour lifetime; another
   wire refuses the declaration at load time. *)
let test_cache_retention_requires_a_provider_contract () =
  let toml = {|[providers.p]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
[runtime.orders.main]
steps = [{ service = "p", model = "m", cache-retention = "2h" }]
|} in
  (match Runtime_toml.parse_string toml with
   | Ok _ -> fail "an unknown cache lifetime silently loaded"
   | Error errors -> check bool "the error names the step's key" true
       (List.exists (fun (error : Runtime_toml.parse_error) ->
            String.equal error.path "runtime.orders.main.steps.1.cache-retention") errors));
  let cfg, binding = parallel_policy_runtime ~provider_id:"glm-coding"
      ~protocol:"openai-compatible-http" ~model_id:"glm-5.3"
      ~policy:"cache-retention = \"1h\"" in
  (match provider_config_for_binding cfg binding with
   | Error error -> check string "another wire refuses the declaration"
       (Printf.sprintf
          "binding %s declares cache-retention = \"1h\", but protocol openai-compatible-http cannot carry that request policy"
          (Runtime_schema.binding_key binding))
       error
   | Ok _ -> fail "a Chat Completions binding silently accepted a cache lifetime");
  let cfg, binding = parallel_policy_runtime ~provider_id:"claude"
      ~protocol:"messages-http" ~model_id:"claude-fable-5" ~policy:"" in
  let provider = { (List.hd cfg.providers) with Runtime_schema.id = "fixture-alias" } in
  let cfg = { cfg with Runtime_schema.providers = [ provider ] } in
  let binding = { binding with Runtime_schema.provider_id = provider.id } in
  let catalog value = Printf.sprintf {|[[providers]]
id = "fixture-provider"
aliases = ["fixture-alias"]
kind = "anthropic"
capabilities_base = "anthropic"
base_url = "https://fixture.invalid"
request_path = "/v1/messages"
auth = "none"
%s
|} value in
  let extended retention =
    provider_config_for_binding cfg { binding with Runtime_schema.cache_retention = retention }
    |> Result.map (fun (config : Llm_provider.Provider_config.t) -> config.cache_extended_ttl) in
  List.iter (fun (declaration, supported) ->
    with_model_catalog (catalog declaration) (fun () ->
      check bool "an undeclared lifetime needs no contract" true (extended None = Ok false);
      check bool "a declared lifetime needs the provider contract" supported
        (Result.is_ok (extended (Some Runtime_schema.Five_minutes)));
      check bool "five minutes asks for no extended lifetime" true
        (match extended (Some Runtime_schema.Five_minutes) with
         | Ok extended -> not extended
         | Error _ -> not supported);
      check bool "one hour reaches the provider config" true
        (match extended (Some Runtime_schema.One_hour) with
         | Ok extended -> supported && extended
         | Error _ -> not supported))
  ) [ "", false; "supports_extended_cache_ttl = false", false;
      "supports_extended_cache_ttl = true", true ];
  (match Llm_provider.Model_catalog.of_toml_string ~source:"cache-contract-type"
      (catalog "supports_extended_cache_ttl = \"true\"") with
   | Error error -> check string "provider contract rejects a string"
       "provider entry \"fixture-provider\" field \"supports_extended_cache_ttl\" expected bool"
       error
   | Ok _ -> fail "provider contract silently accepted a string");
  (* OpenRouter anthropic/claude-* carries top-level cache_control and accepts
     5m / 1h cache-retention on Chat Completions; implicit-only OpenRouter
     models fail closed. *)
  let or_5m_cfg, or_5m_binding = parallel_policy_runtime ~provider_id:"openrouter"
      ~protocol:"openai-compatible-http" ~model_id:"anthropic/claude-opus-5"
      ~policy:"cache-retention = \"5m\"" in
  (match provider_config_for_binding or_5m_cfg or_5m_binding with
   | Ok pc -> check bool "openrouter claude 5m keeps cache_extended_ttl false" false pc.cache_extended_ttl
   | Error error -> fail ("openrouter claude 5m rejected unexpectedly: " ^ error));
  let or_1h_cfg, or_1h_binding = parallel_policy_runtime ~provider_id:"openrouter"
      ~protocol:"openai-compatible-http" ~model_id:"anthropic/claude-opus-5"
      ~policy:"cache-retention = \"1h\"" in
  (match provider_config_for_binding or_1h_cfg or_1h_binding with
   | Ok pc -> check bool "openrouter claude 1h sets cache_extended_ttl true" true pc.cache_extended_ttl
   | Error error -> fail ("openrouter claude 1h rejected unexpectedly: " ^ error));
  List.iter (fun (model_id, retention) ->
    let or_cfg, or_binding = parallel_policy_runtime ~provider_id:"openrouter"
        ~protocol:"openai-compatible-http" ~model_id
        ~policy:(Printf.sprintf "cache-retention = %S" retention) in
    match provider_config_for_binding or_cfg or_binding with
    | Error _ -> ()
    | Ok _ -> failf "implicit-only openrouter model %s must reject cache-retention = %S" model_id retention)
    [ "deepseek/deepseek-v4.1-flash-1214", "1h"
    ; "deepseek/deepseek-v4.1-flash-1017", "1h"
    ; "openai/gpt-5.6-sol", "5m"
    ]

(* A step that says nothing asks for the lifetime of its provider's catalog
   row, an hour at Kimi Code. A step that says one is asked for that. *)
let test_a_silent_step_asks_for_the_cache_lifetime_of_its_provider () =
  let asks_an_hour label expected ~provider_id ~protocol ~model_id policy =
    let cfg, binding = parallel_policy_runtime ~provider_id ~protocol ~model_id ~policy in
    check (result bool string)
      (Printf.sprintf "%s at %s: %s" model_id provider_id label)
      expected
      (provider_config_for_binding cfg binding
       |> Result.map (fun (config : Llm_provider.Provider_config.t) -> config.cache_extended_ttl))
  in
  let listed =
    match Llm_provider.Catalog_snapshot.(models (current ())) with
    | Some catalog -> Llm_provider.Model_catalog.model_entries catalog
    | None -> fail "the packaged catalog has no models"
  in
  List.iter (fun (provider_id, protocol) ->
    let models =
      List.filter_map (fun (entry : Llm_provider.Model_catalog.model_entry) ->
        if Option.equal String.equal entry.provider_name (Some provider_id)
        then Some (Llm_provider.Model_identifiers.Model_id.to_string entry.model_id)
        else None) listed in
    check bool (provider_id ^ " lists models") true (models <> []);
    List.iter (fun model_id ->
      asks_an_hour "a silent step" (Ok true) ~provider_id ~protocol ~model_id "";
      asks_an_hour "five minutes" (Ok false) ~provider_id ~protocol ~model_id
        "cache-retention = \"5m\"") models)
    [ "kimi_coding", "openai-compatible-http"; "kimi_coding_anthropic", "messages-http" ];
  asks_an_hour "a model whose cache wire nobody knows" (Ok false) ~provider_id:"kimi_coding"
    ~protocol:"openai-compatible-http" ~model_id:"kimi-not-listed" "";
  asks_an_hour "a provider that gives none" (Ok false) ~provider_id:"claude"
    ~protocol:"messages-http" ~model_id:"claude-fable-5" ""

let test_provider_routing_filter_requires_a_provider_contract () =
  let parse_invalid ~label ~policy ~expected_key =
    let expected_path = "runtime.orders.main.steps.1." ^ expected_key in
    let toml =
      Printf.sprintf
        {|[providers.p]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
[runtime.orders.main]
steps = [{ service = "p", model = "m", %s }]
|}
        policy
    in
    match Runtime_toml.parse_string toml with
    | Ok _ -> fail (label ^ " must be rejected")
    | Error errors ->
      check bool (label ^ " names " ^ expected_path) true
        (List.exists
           (fun (error : Runtime_toml.parse_error) ->
              String.equal error.path expected_path)
           errors)
  in
  parse_invalid ~label:"empty provider-only" ~policy:"provider-only = []"
    ~expected_key:"provider-only";
  parse_invalid ~label:"empty provider-ignore" ~policy:"provider-ignore = []"
    ~expected_key:"provider-ignore";
  parse_invalid ~label:"blank slug" ~policy:{|provider-only = [""]|}
    ~expected_key:"provider-only";
  parse_invalid ~label:"whitespace slug" ~policy:{|provider-only = ["alibaba us-east-1"]|}
    ~expected_key:"provider-only";
  parse_invalid ~label:"control-char slug" ~policy:{|provider-ignore = ["amazon\tbedrock"]|}
    ~expected_key:"provider-ignore";
  parse_invalid ~label:"duplicate slug case-insensitive"
    ~policy:{|provider-only = ["alibaba/us-east-1", "Alibaba/US-EAST-1"]|}
    ~expected_key:"provider-only";
  parse_invalid ~label:"overlap case-insensitive"
    ~policy:"provider-only = [\"Alibaba/us-east-1\"], provider-ignore = [\"alibaba/us-east-1\"]"
    ~expected_key:"provider-only";
  parse_invalid ~label:"provider-order rejected as unknown key"
    ~policy:{|provider-order = ["alibaba"]|}
    ~expected_key:"provider-order";
  parse_invalid ~label:"provider-sort rejected as unknown key"
    ~policy:{|provider-sort = "price"|}
    ~expected_key:"provider-sort";
  (* OpenRouter accepts a step's provider-only and provider-ignore (including
     endpoint sub-tags) and threads them into Provider_config.t. *)
  let or_cfg, or_binding =
    parallel_policy_runtime ~provider_id:"openrouter"
      ~protocol:"openai-compatible-http" ~model_id:"qwen/qwen3.8-max-0902"
      ~policy:"provider-only = [\"alibaba/us-east-1\", \"deepinfra\"], provider-ignore = [\"amazon-bedrock\"]"
  in
  (match provider_config_for_binding or_cfg or_binding with
   | Ok pc ->
     check (list string) "openrouter provider_only threaded"
       [ "alibaba/us-east-1"; "deepinfra" ] pc.provider_only;
     check (list string) "openrouter provider_ignore threaded"
       [ "amazon-bedrock" ] pc.provider_ignore
   | Error error -> fail ("openrouter provider filter rejected unexpectedly: " ^ error));
  (* Non-supporting Chat Completions and Messages providers fail closed. *)
  let glm_cfg, glm_binding =
    parallel_policy_runtime ~provider_id:"glm-coding"
      ~protocol:"openai-compatible-http" ~model_id:"glm-5.3"
      ~policy:{|provider-ignore = ["amazon-bedrock"]|}
  in
  (match provider_config_for_binding glm_cfg glm_binding with
   | Error error ->
     check string "non-supporting chat provider refuses filter"
       (Printf.sprintf
          "binding %s declares provider-only/provider-ignore, but provider \"glm-coding\" has no catalog-declared provider routing filter contract"
          (Runtime_schema.binding_key glm_binding))
       error
   | Ok _ -> fail "glm-coding silently accepted provider-ignore");
  let claude_cfg, claude_binding =
    parallel_policy_runtime ~provider_id:"claude"
      ~protocol:"messages-http" ~model_id:"claude-fable-5"
      ~policy:{|provider-only = ["anthropic"]|}
  in
  (match provider_config_for_binding claude_cfg claude_binding with
   | Error error ->
     check string "messages-http refuses filter"
       (Printf.sprintf
          "binding %s declares provider-only/provider-ignore, but protocol messages-http cannot carry that request policy"
          (Runtime_schema.binding_key claude_binding))
       error
   | Ok _ -> fail "messages-http silently accepted provider-only");
  let catalog_bad_type = {|[[providers]]
id = "fixture-provider"
kind = "openai_compat"
capabilities_base = "openrouter"
base_url = "https://fixture.invalid"
request_path = "/chat/completions"
auth = "none"
supports_provider_routing_filter = "true"
|} in
  match Llm_provider.Model_catalog.of_toml_string ~source:"routing-filter-type" catalog_bad_type with
  | Error error ->
    check string "provider contract rejects a string"
      "provider entry \"fixture-provider\" field \"supports_provider_routing_filter\" expected bool"
      error
  | Ok _ -> fail "provider contract silently accepted a string"

(* #37849. A config that names a provider reads bare rows only when that
   provider declares serves_bare_models. The runtime mirrors the Terminal-Bench
   anthropic lane: effort = "high" and a capabilities block that keeps
   the binding on the catalogued branch. The model id carries a date suffix that
   only the bare row's prefix covers, since a scoped row would need the exact
   id. *)
let bare_rows_runtime ~provider_id ~model_id =
  let toml = Printf.sprintf
    {|[runtime]
default = "main"
[providers.%s]
protocol = "messages-http"
endpoint = "http://127.0.0.1:1"
[providers.%s.credentials]
type = "inline"
value = "fixture-no-account"
[runtime.orders.main]
steps = [{ service = "%s", model = "%s", effort = "high", max-tokens = 4096 }]
[runtime.services.%s.models."%s"]
tools-support = true
thinking-support = true
capabilities = { max-output-tokens = 64000 }
|} provider_id provider_id provider_id model_id provider_id model_id
  in
  match Runtime_toml.parse_string toml with
  | Error errors -> failf "bare rows config failed: %s"
      (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) ->
           e.path ^ ": " ^ e.message) errors))
  | Ok cfg ->
    match cfg.bindings with
    | [ binding ] -> cfg, binding
    | _ -> fail "expected one bare rows binding"

let test_declared_provider_reads_bare_rows_only_when_it_serves_them () =
  let cfg, binding = bare_rows_runtime ~provider_id:"fixture-provider"
      ~model_id:"fixture-model" in
  let catalog declaration = Printf.sprintf {|[[providers]]
id = "fixture-provider"
kind = "anthropic"
capabilities_base = "anthropic"
base_url = "https://fixture.invalid"
request_path = "/v1/messages"
auth = "none"
%s

[[models]]
model_id = "fixture-model"
base = "anthropic"
accepted_reasoning_efforts = ["low", "high"]
|} declaration in
  List.iter (fun (declaration, serves) ->
    with_model_catalog (catalog declaration) (fun () ->
      match provider_config_for_binding cfg binding with
      | Error error ->
        failf "%S: the binding was refused before the effort check: %s"
          declaration error
      | Ok config ->
        check bool
          (Printf.sprintf "%S: high reaches the bare row's ladder" declaration)
          serves
          (Result.is_ok
             (Llm_provider.Provider_config.validate_reasoning_effort_request config)))
  ) [ "", false; "serves_bare_models = []", false;
      "serves_bare_models = [\"foreign-model\"]", false;
      "serves_bare_models = [\"fixture-model\"]", true ];
  List.iter (fun declaration ->
    match Llm_provider.Model_catalog.of_toml_string ~source:"serves-bare-rows-type"
        (catalog declaration) with
    | Error error -> check string "the declaration requires a family array"
        "provider entry \"fixture-provider\" field \"serves_bare_models\" expected string array"
        error
    | Ok _ -> fail "serves_bare_models silently accepted a non-array")
    ["serves_bare_models = true"; "serves_bare_models = false";
     "serves_bare_models = \"fixture-model\""; "serves_bare_models = [1]"];
  List.iter (fun (declaration, expected) ->
    match Llm_provider.Model_catalog.of_toml_string ~source:"serves-bare-rows-family"
        (catalog declaration) with
    | Error error -> check string "invalid family declaration is rejected" expected error
    | Ok _ -> fail "serves_bare_models accepted an invalid family")
    [ "serves_bare_models = [\"\"]",
      "provider entry \"fixture-provider\" field \"serves_bare_models\" must not contain empty strings"
    ; "serves_bare_models = [\" fixture-model\"]",
      "provider entry \"fixture-provider\" field \"serves_bare_models\" must not contain padded strings"
    ; "serves_bare_models = [\"fixture-model\", \"FIXTURE-MODEL\"]",
      "provider entry \"fixture-provider\" field \"serves_bare_models\" must not contain duplicate model ids"
    ]

(* #37086. The fixture above proves the mechanism; this proves the shipped
   declarations. With the embedded catalog, the Terminal-Bench anthropic lane
   (provider "claude", effort "high", a capabilities block) builds a Messages
   request that carries effort "high". *)
let test_bench_anthropic_lane_sends_high_with_the_embedded_catalog () =
  let module Json = Yojson.Safe.Util in
  (Llm_provider.Catalog_snapshot.reset ());
  List.iter (fun model_id ->
    let cfg, binding = bare_rows_runtime ~provider_id:"claude" ~model_id in
    match provider_config_for_binding cfg binding with
    | Error error -> failf "%s: the binding was refused: %s" model_id error
    | Ok config ->
      check (option string) (model_id ^ ": provider") (Some "claude")
        config.provider_id;
      match Llm_provider.Backend_anthropic.build_request_artifact
              ~config ~messages:[] () with
      | Error error -> failf "%s: the Messages request was refused: %s" model_id
          (Llm_provider.Backend_anthropic.required_output_token_error_message
             config error)
      | Ok artifact ->
        let body = Llm_provider.Backend_anthropic.request_payload artifact
                   |> Yojson.Safe.from_string in
        check string (model_id ^ ": wire effort") "high"
          (body |> Json.member "output_config" |> Json.member "effort"
           |> Json.to_string)
  ) [ "claude-fable-5"; "claude-fable-5-1"; "claude-fable-5-2" ]

type snapshot_auth = Snapshot_no_auth | Snapshot_api_key | Snapshot_unknown

let snapshot_auth_catalog auth =
  let source = match auth with
    | Snapshot_unknown -> ""
    | Snapshot_no_auth | Snapshot_api_key -> Printf.sprintf {|
[[providers]]
id = "dispatch-snapshot"
kind = "openai_compat"
base_url = "https://dispatch.invalid/v1"
request_path = "/v1/chat/completions"
auth = "%s"
capabilities_base = "openai_chat"
|} (match auth with Snapshot_no_auth -> "none" | Snapshot_api_key -> "api-key"
       | Snapshot_unknown -> assert false) in
  match Llm_provider.Model_catalog.of_toml_string ~source:"dispatch auth snapshot fixture" source with
  | Ok catalog -> catalog | Error detail -> fail detail

let with_snapshot_auth_catalog auth run =
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () -> Llm_provider.Catalog_snapshot.publish previous)
    (fun () -> (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some ((snapshot_auth_catalog auth))) ~providers:(None))); run ())

let snapshot_auth_runtime ?credential () =
  let credential = match credential with
    | None -> ""
    | Some env -> Printf.sprintf
        "[providers.dispatch-snapshot.credentials]\ntype = \"env\"\nkey = %S\n" env in
  let source = {|
[providers.dispatch-snapshot]
protocol = "openai-compatible-http"
endpoint = "https://dispatch.invalid/v1"
|} ^ credential ^ {|
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "dispatch-snapshot", model = "dispatch-model" }]
[runtime.services.dispatch-snapshot.models.dispatch-model]
max-context = 4096
tools-support = false
|} in
  let cfg = match Runtime_toml.parse_string source with
    | Ok cfg -> cfg | Error _ -> fail "dispatch auth fixture must parse" in
  let binding = match cfg.Runtime_schema.bindings with
    | [binding] -> binding | _ -> fail "one dispatch binding required" in
  match Runtime_instance.of_binding cfg binding with
  | Ok runtime -> runtime
  | Error reason -> fail (Runtime_config_error.string_of_drop_reason reason)

let check_snapshot_auth label expected runtime =
  let provider_config = agent_core_provider_config_or_fail runtime in
  let result = Runtime_instance.validate_dispatch_credential ~provider_config runtime in
  match expected, result with
  | (Snapshot_no_auth | Snapshot_unknown), Ok () -> ()
  | Snapshot_api_key, Error (Runtime_instance.Undeclared_credential {provider_id}) ->
    check string label "dispatch-snapshot" provider_id
  | (Snapshot_no_auth | Snapshot_unknown), Error error ->
    failf "%s: original binding was refused: %s" label
      (Runtime_instance.dispatch_credential_error_to_string error)
  | Snapshot_api_key, Ok () -> failf "%s: missing credential requirement was erased" label
  | Snapshot_api_key, Error error ->
    failf "%s: wrong credential refusal: %s" label
      (Runtime_instance.dispatch_credential_error_to_string error)

let test_dispatch_auth_catalog_snapshot ~before ~after () =
  with_snapshot_auth_catalog before (fun () ->
    let original = snapshot_auth_runtime () in
    check_snapshot_auth "original selection before reload" before original;
    (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some ((snapshot_auth_catalog after))) ~providers:(None)));
    check_snapshot_auth "original selection after reload" before original;
    check_snapshot_auth "fresh selection after reload" after (snapshot_auth_runtime ()))

let test_dispatch_auth_alias_snapshot () =
  with_snapshot_auth_catalog Snapshot_api_key (fun () ->
    with_env "OLLAMA_CLOUD_API_KEY" "" (fun () ->
      with_env "OLLAMA_API_KEY" "original-reference-value" (fun () ->
        let original = snapshot_auth_runtime ~credential:"OLLAMA_CLOUD_API_KEY" () in
        let config = agent_core_provider_config_or_fail original in
        check (option string) "materialized request uses the selected alias"
          (Some "Bearer original-reference-value")
          (normalized_header_value "authorization" (Llm_provider.Provider_config.auth_headers_for_config config));
        let expected_scope = Runtime_quota_window.scope_of_credential ~provider_id:"dispatch-snapshot"
          (Some (Runtime_schema.Env "OLLAMA_API_KEY")) in
        Unix.putenv "OLLAMA_CLOUD_API_KEY" "replacement-reference-value";
        Unix.putenv "OLLAMA_API_KEY" "";
        check bool "quota attribution retains original alias" true
          (Runtime_quota_window.scope_equal expected_scope (Runtime_instance.quota_scope_of_runtime original));
        let empty = {config with Llm_provider.Provider_config.api_key = Llm_provider.Secret.of_string ""} in
        match Runtime_instance.validate_dispatch_credential ~provider_config:empty original with
        | Error (Runtime_instance.Required_env_credential_missing {provider_id;env_key}) ->
          check string "missing credential belongs to selected provider" "dispatch-snapshot" provider_id;
          check string "missing credential names original selected alias" "OLLAMA_API_KEY" env_key
        | Error error -> fail (Runtime_instance.dispatch_credential_error_to_string error)
        | Ok () -> fail "emptied required credential must be refused")))

let test_dispatch_auth_fresh_alias_selection () =
  with_snapshot_auth_catalog Snapshot_api_key (fun () ->
    with_env "OLLAMA_CLOUD_API_KEY" "" (fun () ->
      with_env "OLLAMA_API_KEY" "original-reference-value" (fun () ->
        let original = snapshot_auth_runtime ~credential:"OLLAMA_CLOUD_API_KEY" () in
        Unix.putenv "OLLAMA_CLOUD_API_KEY" "replacement-reference-value";
        Unix.putenv "OLLAMA_API_KEY" "";
        let fresh = snapshot_auth_runtime ~credential:"OLLAMA_CLOUD_API_KEY" () in
        let headers runtime =
          agent_core_provider_config_or_fail runtime
          |> Llm_provider.Provider_config.auth_headers_for_config in
        check (option string) "existing request keeps the original secret"
          (Some "Bearer original-reference-value")
          (normalized_header_value "authorization" (headers original));
        check (option string) "fresh request selects the new preferred alias"
          (Some "Bearer replacement-reference-value")
          (normalized_header_value "authorization" (headers fresh));
        let expected_scope = Runtime_quota_window.scope_of_credential
          ~provider_id:"dispatch-snapshot" (Some (Runtime_schema.Env "OLLAMA_CLOUD_API_KEY")) in
        check bool "fresh request and quota scope select the same new alias" true
          (Runtime_quota_window.scope_equal expected_scope (Runtime_instance.quota_scope_of_runtime fresh));
        check bool "separate alias selections have separate account scopes" false
          (Runtime_quota_window.scope_equal
            (Runtime_instance.quota_scope_of_runtime original)
            (Runtime_instance.quota_scope_of_runtime fresh));
        let config = agent_core_provider_config_or_fail fresh in
        let empty = {config with Llm_provider.Provider_config.api_key = Llm_provider.Secret.empty} in
        match Runtime_instance.validate_dispatch_credential ~provider_config:empty fresh with
        | Error (Runtime_instance.Required_env_credential_missing {env_key;_}) ->
          check string "fresh missing-auth reason uses its own selected alias" "OLLAMA_CLOUD_API_KEY" env_key
        | Error error -> fail (Runtime_instance.dispatch_credential_error_to_string error)
        | Ok () -> fail "fresh required credential remains required")))

let test_dispatch_auth_selected_file_is_not_reopened () =
  let path = Filename.temp_file "runtime-selected-credential-" ".key" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path)
    (fun () ->
      Unix.chmod path 0o600;
      Out_channel.with_open_bin path (fun out -> output_string out "fixture-selected-file-key");
      let provider = {runpod_provider with credentials=Some (Runtime_schema.File path)} in
      let runtime = runtime_or_fail ~provider () in
      let config = agent_core_provider_config_or_fail runtime in
      Unix.unlink path;
      check (option string) "selected request retains the original file value"
        (Some "Bearer fixture-selected-file-key")
        (normalized_header_value "authorization" (Llm_provider.Provider_config.auth_headers_for_config config));
      let empty = {config with Llm_provider.Provider_config.api_key=Llm_provider.Secret.empty} in
      (match Runtime_instance.validate_dispatch_credential ~provider_config:empty runtime with
       | Error (Runtime_instance.Declared_credential_unavailable {provider_id;carrier=Agent_core.Error.FileCredential}) ->
         check string "unavailable final secret keeps its selected file carrier" "runpod_mtp" provider_id
       | Error error -> fail (Runtime_instance.dispatch_credential_error_to_string error)
       | Ok () -> fail "an emptied selected file credential must be refused");
      let selected_scope = Runtime_quota_window.scope_of_credential ~provider_id:provider.id provider.credentials in
      check bool "quota still belongs to the selected file reference" true
        (Runtime_quota_window.scope_equal selected_scope (Runtime_instance.quota_scope_of_runtime runtime));
      match Runtime_adapter.materialize_credentials ~provider_id:provider.id
          ~credential:provider.credentials with
      | Error _ -> ()
      | Ok _ -> fail "fresh selection cannot load the removed credential file")

let check_selected_dashboard_probe ?declared_auth_kind ?hidden ?credential_required ?auth_present
    ~authorization runtime =
  let calls = ref 0 in
  let json = with_dashboard_probe_http_get
    (fun ~url:_ ~headers ~timeout_sec:_ ->
      incr calls;
      check bool "probe uses the retained runtime's selected credential" true
        (Option.equal String.equal authorization
          (normalized_header_value "authorization" headers));
      Ok (200, ["content-type","application/json"], {|{"data":[]}|}))
    (fun () ->
      Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
        [runtime]) in
  check int "one selected-account metadata request" 1 !calls;
  let probe = first_provider_probe json in
  check string "selected runtime probe reaches the provider" "reachable"
    Yojson.Safe.Util.(member "status" probe |> to_string);
  Option.iter (fun expected -> check string "auth kind names the declared kind"
    expected Yojson.Safe.Util.(member "auth_kind" probe |> to_string)) declared_auth_kind;
  (* A member reads the probe rows: where the credential lives is an admin
     read (RFC operator-quota-under-accounts §4.2). *)
  Option.iter (fun name ->
    let text = Yojson.Safe.to_string json in
    let found =
      let n = String.length name and m = String.length text in
      let rec at i = i + n <= m && (String.equal (String.sub text i n) name || at (i + 1)) in
      n > 0 && at 0
    in
    check bool "the probe row never says where the credential lives" false found) hidden;
  Option.iter (fun expected -> check bool "probe projects its selected requirement"
    expected Yojson.Safe.Util.(member "credential_required" probe |> to_bool)) credential_required;
  Option.iter (fun expected -> check bool "auth presence describes selected request headers"
    expected Yojson.Safe.Util.(member "auth_present" probe |> to_bool)) auth_present

let test_dashboard_probe_keeps_selected_env ~replacement () =
  let env_key = "MASC_TEST_SELECTED_PROBE_KEY_D8A3" in
  with_env env_key "fixture-original-probe-key" (fun () ->
    let provider = {runpod_provider with credentials=Some (Runtime_schema.Env env_key)} in
    let original = runtime_or_fail ~provider () in
    Unix.putenv env_key replacement;
    check_selected_dashboard_probe
      ~authorization:(Some "Bearer fixture-original-probe-key") original;
    if replacement <> "" then
      check_selected_dashboard_probe ~authorization:(Some ("Bearer " ^ replacement))
        (runtime_or_fail ~provider ()))

let test_dashboard_probe_uses_selected_alias () =
  with_env "OLLAMA_CLOUD_API_KEY" "" (fun () ->
    with_env "OLLAMA_API_KEY" "fixture-fallback-probe-key" (fun () ->
      let provider = {runpod_provider with credentials=Some (Runtime_schema.Env "OLLAMA_CLOUD_API_KEY")} in
      check_selected_dashboard_probe ~declared_auth_kind:"env"
        ~hidden:"OLLAMA_CLOUD_API_KEY"
        ~authorization:(Some "Bearer fixture-fallback-probe-key")
        (runtime_or_fail ~provider ())))

let test_dashboard_probe_does_not_reopen_selected_file () =
  let path = Filename.temp_file "runtime-selected-probe-" ".key" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path)
    (fun () ->
      Unix.chmod path 0o600;
      Out_channel.with_open_bin path (fun out -> output_string out "fixture-selected-probe-file-key");
      let provider = {runpod_provider with credentials=Some (Runtime_schema.File path)} in
      let original = runtime_or_fail ~provider () in
      Unix.unlink path;
      check_selected_dashboard_probe
        ~authorization:(Some "Bearer fixture-selected-probe-file-key") original;
      match Runtime_adapter.materialize_credentials ~provider_id:provider.id
          ~credential:provider.credentials with
      | Error _ -> ()
      | Ok _ -> fail "fresh credential selection must not load a deleted File")

let test_dashboard_probe_respects_selected_requirement () =
  with_snapshot_auth_catalog Snapshot_api_key (fun () ->
    let runtime = snapshot_auth_runtime () in
    let calls = ref 0 in
    let json = with_dashboard_probe_http_get
      (fun ~url:_ ~headers:_ ~timeout_sec:_ -> incr calls; Ok (200, [], {|{"data":[]}|}))
      (fun () -> Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
        [runtime]) in
    check int "missing selected credential refuses before HTTP" 0 !calls;
    let probe = first_provider_probe json in
    check string "probe reports selected missing authentication" "missing_auth"
      Yojson.Safe.Util.(member "status" probe |> to_string);
    check bool "requirement comes from selected admission" true
      Yojson.Safe.Util.(member "credential_required" probe |> to_bool))

let test_dashboard_probe_refuses_missing_selection () =
  let runtime = runtime_or_fail () in
  let config = agent_core_provider_config_or_fail runtime in
  check bool "negative control retains a nonempty selected key" false
    (Llm_provider.Secret.is_empty config.api_key);
  let calls = ref 0 in
  let json = with_dashboard_probe_http_get
    (fun ~url:_ ~headers:_ ~timeout_sec:_ -> incr calls; Ok (200, [], {|{"data":[]}|}))
    (fun () -> Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
      [{runtime with credential_admission=None}]) in
  check int "missing authority refuses before sending even a nonempty key" 0 !calls;
  check string "missing authority cannot report a reachable account" "missing_auth"
    Yojson.Safe.Util.(member "status" (first_provider_probe json) |> to_string)

let test_dashboard_probe_uses_selected_header_fields () =
  let provider = {runpod_provider with protocol="gemini-http";
    api_format=Runtime_schema.Gemini_api;headers=Some ["X-Declared", "declaration"]} in
  let runtime = runtime_or_fail ~provider () in
  let config = agent_core_provider_config_or_fail runtime in
  let config = {config with Llm_provider.Provider_config.auth_scheme=Bearer_token;
    headers=["X-Selected", "selected-context"]} in
  let runtime = {runtime with
    execution=Runtime_execution.Agent_core (Runtime_account_access.seal_api config)} in
  let calls = ref 0 in
  let json = with_dashboard_probe_http_get
    (fun ~url:_ ~headers ~timeout_sec:_ ->
      incr calls;
      check bool "selected scheme overrides the codec's default auth header" true
        (Option.equal String.equal (Some "Bearer rp-test-token")
          (normalized_header_value "authorization" headers));
      check bool "selected bearer scheme does not also emit Gemini's API-key header" true
        (Option.is_none (normalized_header_value "x-goog-api-key" headers));
      check bool "selected non-auth headers reach the metadata request" true
        (Option.equal String.equal (Some "selected-context")
          (normalized_header_value "x-selected" headers));
      check bool "old declaration headers do not replace the selected fields" true
        (Option.is_none (normalized_header_value "x-declared" headers));
      Ok (200, [], {|{"data":[]}|}))
    (fun () -> Server_dashboard_http_runtime_info.dashboard_runtime_probe_payload_json_of_runtimes
      [runtime]) in
  check int "selected header fields produce one request" 1 !calls;
  check string "selected static auth scheme reaches the provider" "reachable"
    Yojson.Safe.Util.(member "status" (first_provider_probe json) |> to_string)

let test_dashboard_probe_preserves_unrequired_selection ~auth () =
  with_snapshot_auth_catalog auth (fun () ->
    check_selected_dashboard_probe ~declared_auth_kind:"none"
      ~credential_required:false ~auth_present:false ~authorization:None
      (snapshot_auth_runtime ()))

let responses_toml ?(model_id = "gpt-5.5") ?(provider_extra = "") ?(step_extra = "")
    ?(request_path = Some "/responses") () =
    Printf.sprintf
      {|[runtime]
default = "main"

[providers.openai-responses]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com/v1"
%s
%s

[providers.openai-responses.credentials]
type = "inline"
value = "sk-fixture"

[runtime.orders.main]
steps = [{ service = "openai-responses", model = "%s"%s }]
|}
      (Option.fold ~none:"" ~some:(Printf.sprintf "request-path = %S") request_path)
      provider_extra model_id (and_also step_extra)
;;

let test_responses_shared_dispatch_materialization () =
  let shared = {|
[providers.openai-responses.shared-dispatch]
origin = "https://coordinator.invalid"
authority-id = "019b0000-0000-7000-8000-000000000001"
service-token-file = "/private/worker/credential"
state-dir = "/private/worker/state"
timeout-s = 2.0
|} in
  let config request_path =
    Runtime_toml.parse_string (responses_toml ~request_path ~provider_extra:"admission-account = \"team\"" () ^ shared) in
  List.iter (fun path ->
    let cfg = Result.get_ok (config path) in
    let binding = Result.get_ok (provider_config_for_binding cfg (List.hd cfg.bindings)) in
    check bool "resolved Responses wire" true
      (Llm_provider.Provider_config.request_path_targets_responses_api binding.request_path);
    check bool "bound shared dispatcher" true (Option.is_some binding.generation_authority))
    [Some "/responses"; None];
  check bool "explicit Chat Completions cannot claim shared capacity" true
    (Result.is_error (config (Some "/chat/completions")))
;;

let test_openai_responses_cache_retention_store_and_truncation () =
  let parse_ok toml =
    match Runtime_toml.parse_string toml with
    | Ok cfg -> cfg
    | Error errors ->
      failf "expected TOML to parse: %s"
        (String.concat "; "
           (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors))
  in
  (* Pre-5.6 Responses model (gpt-5.5) accepts prompt_cache_retention + store + truncation. *)
  List.iter
    (fun (raw, expected) ->
       let cfg =
         parse_ok
           (responses_toml
              ~model_id:"gpt-5.5"
              ~provider_extra:"store = false\ntruncation = \"disabled\""
              ~step_extra:(Printf.sprintf "cache-retention = %S" raw)
              ())
       in
       match cfg.bindings with
       | [ binding ] ->
         (match provider_config_for_binding cfg binding with
          | Error msg -> failf "openai-responses gpt-5.5 %s rejected: %s" raw msg
          | Ok pc ->
            check bool (raw ^ " keeps cache_extended_ttl false") false pc.cache_extended_ttl;
            check bool (raw ^ " wires prompt_cache_retention") true
              (pc.prompt_cache_retention = Some expected);
            check (option bool) "store = false wired" (Some false) pc.store;
            check bool "truncation = disabled wired" true
              (pc.truncation = Some Llm_provider.Provider_config.Truncation_disabled))
       | _ -> fail "expected one binding")
    [ "in_memory", Llm_provider.Provider_config.Prompt_cache_in_memory
    ; "24h", Llm_provider.Provider_config.Prompt_cache_24h
    ];
  (* GPT-5.6+ / GPT-6 Responses models (supports_explicit_cache_opt_out = true)
     accept store/truncation while failing closed on legacy prompt_cache_retention. *)
  (let cfg =
     parse_ok
       (responses_toml
          ~model_id:"gpt-6-sol"
          ~provider_extra:"store = false\ntruncation = \"disabled\""
          ())
   in
   match provider_config_for_binding cfg (List.hd cfg.bindings) with
   | Error msg -> failf "openai-responses gpt-6-sol store/truncation rejected: %s" msg
   | Ok pc ->
     check (option bool) "gpt-6-sol store = false wired" (Some false) pc.store;
     check bool "gpt-6-sol truncation = disabled wired" true
       (pc.truncation = Some Llm_provider.Provider_config.Truncation_disabled));
  List.iter
    (fun raw ->
       let cfg =
         parse_ok
           (responses_toml
              ~model_id:"gpt-6-sol"
              ~step_extra:(Printf.sprintf "cache-retention = %S" raw)
              ())
       in
       match provider_config_for_binding cfg (List.hd cfg.bindings) with
       | Error msg ->
         check bool ("gpt-6-sol refusal mentions prompt_cache_options for " ^ raw) true
           (String_util.contains_substring msg "prompt_cache_options")
       | Ok _ -> failf "gpt-6-sol must reject legacy prompt_cache_retention = %S" raw)
    [ "in_memory"; "24h" ];
  (* Anthropic TTLs ("5m" | "1h") must fail closed on OpenAI Responses. *)
  List.iter
    (fun raw ->
       let cfg = parse_ok (responses_toml ~step_extra:(Printf.sprintf "cache-retention = %S" raw) ()) in
       match provider_config_for_binding cfg (List.hd cfg.bindings) with
       | Error _ -> ()
       | Ok _ -> failf "openai-responses must reject cache-retention = %S" raw)
    [ "5m"; "1h" ];
  (* OpenAI retentions ("in_memory" | "24h") must fail closed on Anthropic, OpenRouter, Kimi. *)
  List.iter
    (fun (provider_id, protocol, model_id) ->
       List.iter
         (fun raw ->
            let cfg, binding =
              parallel_policy_runtime ~provider_id ~protocol ~model_id
                ~policy:(Printf.sprintf "cache-retention = %S" raw)
            in
            match provider_config_for_binding cfg binding with
            | Error _ -> ()
            | Ok _ ->
              failf "%s (%s) must reject OpenAI cache-retention = %S" provider_id model_id raw)
         [ "in_memory"; "24h" ])
    [ "claude", "messages-http", "claude-sonnet-5-5"
    ; "openrouter", "openai-compatible-http", "anthropic/claude-opus-5"
    ; "kimi_coding", "openai-compatible-http", "kimi-for-coding"
    ];
  (* Invalid cache-retention error names all four valid spellings. *)
  (match Runtime_toml.parse_string (responses_toml ~step_extra:"cache-retention = \"2h\"" ()) with
   | Ok _ -> fail "invalid cache-retention must fail at TOML parse"
   | Error errors ->
     check bool "cache-retention error lists 5m, 1h, in_memory, 24h" true
       (List.exists
          (fun (e : Runtime_toml.parse_error) ->
             String.equal e.path "runtime.orders.main.steps.1.cache-retention"
             && String_util.contains_substring e.message "\"in_memory\""
             && String_util.contains_substring e.message "\"24h\""
             && String_util.contains_substring e.message "\"5m\""
             && String_util.contains_substring e.message "\"1h\"")
          errors));
  (* store/truncation must fail closed on non-Responses protocols and invalid values. *)
  (match Runtime_toml.parse_string (responses_toml ~provider_extra:"truncation = \"drop\"" ()) with
   | Ok _ -> fail "invalid truncation value must fail closed"
   | Error errors ->
     check bool "invalid truncation names key" true
       (List.exists (fun (e : Runtime_toml.parse_error) ->
          String.equal e.path "providers.openai-responses.truncation") errors));
  List.iter
    (fun (provider_id, protocol, endpoint, model_id) ->
       let toml =
         Printf.sprintf
           {|[runtime]
default = "main"
[providers.%s]
protocol = "%s"
endpoint = "%s"
store = false
truncation = "auto"
[providers.%s.credentials]
type = "inline"
value = "fixture-key"
[runtime.orders.main]
steps = [{ service = "%s", model = "%s" }]
|}
           provider_id protocol endpoint provider_id provider_id model_id
       in
       let cfg = parse_ok toml in
       match provider_config_for_binding cfg (List.hd cfg.bindings) with
       | Error _ -> ()
       | Ok _ -> failf "%s (%s) must reject Responses store/truncation" provider_id protocol)
    [ "claude", "messages-http", "https://api.anthropic.com", "claude-sonnet-5-5"
    ; "openai", "openai-compatible-http", "https://api.openai.com/v1", "gpt-5.5"
    ; "gemini", "gemini-http", "https://generativelanguage.googleapis.com/v1beta", "gemini-3.8-flash"
    ; "ollama", "ollama-http", "http://127.0.0.1:11434", "gemma4:26b"
    ];
  (* A non-OpenAI_compat wire kind (e.g. Glm) must fail closed on store,
     truncation, and prompt_cache_retention even when request-path is "/v1/responses". *)
  let glm_responses_path_toml ?(provider_extra = "") ?(step_extra = "") () =
    Printf.sprintf
      {|[runtime]
default = "main"
[providers.glm-coding]
protocol = "openai-compatible-http"
endpoint = "https://api.z.ai/api/coding/paas/v4"
request-path = "/v1/responses"
%s
[providers.glm-coding.credentials]
type = "inline"
value = "fixture-glm-key"
[runtime.orders.main]
steps = [{ service = "glm-coding", model = "glm-5.3"%s }]
|}
      provider_extra (and_also step_extra)
  in
  let cfg_glm_opts =
    parse_ok (glm_responses_path_toml ~provider_extra:"store = false\ntruncation = \"disabled\"" ())
  in
  (match provider_config_for_binding cfg_glm_opts (List.hd cfg_glm_opts.bindings) with
   | Error _ -> ()
   | Ok _ -> fail "Glm provider with /v1/responses must reject Responses store/truncation");
  let glm_catalog =
    {|[[providers]]
id = "glm-coding"
kind = "glm"
capabilities_base = "glm"
base_url = "https://api.z.ai/api/coding/paas/v4"
request_path = "/v1/responses"
auth = "none"
supports_prompt_cache_retention = true
|}
  in
  with_model_catalog glm_catalog (fun () ->
    List.iter
      (fun raw ->
         let cfg_glm_ret =
           parse_ok (glm_responses_path_toml ~step_extra:(Printf.sprintf "cache-retention = %S" raw) ())
         in
         match provider_config_for_binding cfg_glm_ret (List.hd cfg_glm_ret.bindings) with
         | Error _ -> ()
         | Ok _ ->
           failf "Glm provider with /v1/responses must reject cache-retention = %S" raw)
      [ "in_memory"; "24h" ])
;;

let test_gemini_explicit_context_cache_ttl_wiring () =
  let parse_ok toml =
    match Runtime_toml.parse_string toml with
    | Ok cfg -> cfg
    | Error errors ->
      failf "expected Gemini TOML to parse: %s"
        (String.concat "; "
           (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors))
  in
  let gemini_toml ?(provider_extra = "") ?(step_extra = "") ~model_id () =
    Printf.sprintf
      {|[runtime]
default = "main"

[providers.gemini]
protocol = "gemini-http"
endpoint = "https://generativelanguage.googleapis.com/v1beta"
%s

[providers.gemini.credentials]
type = "inline"
value = "fixture-gemini-key"

[runtime.orders.main]
steps = [{ service = "gemini", model = "%s"%s }]
|}
      provider_extra model_id (and_also step_extra)
  in
  (* Gemini 3 inherits provider TTL and honors model override. *)
  let cfg_prov =
    parse_ok (gemini_toml ~provider_extra:"explicit-context-cache-ttl-s = 600" ~model_id:"gemini-3.8-flash" ())
  in
  (match provider_config_for_binding cfg_prov (List.hd cfg_prov.bindings) with
   | Ok pc ->
     check (option int) "gemini-3.8-flash inherits provider TTL" (Some 600)
       pc.explicit_context_cache_ttl_s
   | Error msg -> fail ("gemini-3.8-flash provider TTL failed: " ^ msg));
  let cfg_model =
    parse_ok
      (gemini_toml
         ~provider_extra:"explicit-context-cache-ttl-s = 600"
         ~step_extra:"explicit-context-cache-ttl-s = 1200"
         ~model_id:"gemini-3.8-flash"
         ())
  in
  (match provider_config_for_binding cfg_model (List.hd cfg_model.bindings) with
   | Ok pc ->
     check (option int) "model TTL overrides provider TTL" (Some 1200)
       pc.explicit_context_cache_ttl_s
   | Error msg -> fail ("gemini-3.8-flash model TTL failed: " ^ msg));
  (* Gemini 4 does not support explicit caching: provider TTL stays None,
     while explicit model-level TTL fails closed. *)
  let cfg_g4_prov =
    parse_ok (gemini_toml ~provider_extra:"explicit-context-cache-ttl-s = 600" ~model_id:"gemini-4-neon" ())
  in
  (match provider_config_for_binding cfg_g4_prov (List.hd cfg_g4_prov.bindings) with
   | Ok pc ->
     check (option int) "gemini-4-neon skips provider-level explicit cache TTL" None
       pc.explicit_context_cache_ttl_s
   | Error msg -> fail ("gemini-4-neon under shared Gemini provider TTL failed: " ^ msg));
  let cfg_g4_model =
    parse_ok (gemini_toml ~step_extra:"explicit-context-cache-ttl-s = 600" ~model_id:"gemini-4-neon" ())
  in
  (match provider_config_for_binding cfg_g4_model (List.hd cfg_g4_model.bindings) with
   | Error _ -> ()
   | Ok _ -> fail "gemini-4-neon must reject model-level explicit-context-cache-ttl-s");
  (* Vertex AI (protocol = "vertex-gemini" without catalog-provider) resolves
     Gemini catalog capabilities so Gemini 3 wires explicit-context-cache-ttl-s
     and Gemini 4 skips provider TTL / refuses model TTL. *)
  let vertex_toml ?(provider_extra = "") ?(step_extra = "") ~model_id () =
    Printf.sprintf
      {|[runtime]
default = "main"

[providers.vertex]
protocol = "vertex-gemini"
endpoint = "https://us-central1-aiplatform.googleapis.com/v1/projects/fixture-project/locations/us-central1/publishers/google"
%s

[runtime.orders.main]
steps = [{ service = "vertex", model = "%s"%s }]
|}
      provider_extra model_id (and_also step_extra)
  in
  let cfg_v_prov =
    parse_ok (vertex_toml ~provider_extra:"explicit-context-cache-ttl-s = 600" ~model_id:"gemini-3.8-flash" ())
  in
  (match provider_config_for_binding cfg_v_prov (List.hd cfg_v_prov.bindings) with
   | Ok pc ->
     check (option int) "vertex gemini-3.8-flash inherits provider TTL" (Some 600)
       pc.explicit_context_cache_ttl_s;
     (match Llm_provider.Provider_config.capabilities_for_config_model pc with
      | Some caps ->
        check bool "vertex gemini-3.8-flash resolves Gemini_explicit_cached_content" true
          (caps.prompt_cache_wire = Llm_provider.Capabilities.Gemini_explicit_cached_content)
      | None -> fail "vertex gemini-3.8-flash must resolve Gemini catalog capabilities")
   | Error msg -> fail ("vertex gemini-3.8-flash provider TTL failed: " ^ msg));
  let cfg_v_model =
    parse_ok
      (vertex_toml
         ~provider_extra:"explicit-context-cache-ttl-s = 600"
         ~step_extra:"explicit-context-cache-ttl-s = 1200"
         ~model_id:"gemini-3.8-flash"
         ())
  in
  (match provider_config_for_binding cfg_v_model (List.hd cfg_v_model.bindings) with
   | Ok pc ->
     check (option int) "vertex gemini-3.8-flash model TTL overrides provider TTL" (Some 1200)
       pc.explicit_context_cache_ttl_s
   | Error msg -> fail ("vertex gemini-3.8-flash model TTL failed: " ^ msg));
  let cfg_v_g4_prov =
    parse_ok (vertex_toml ~provider_extra:"explicit-context-cache-ttl-s = 600" ~model_id:"gemini-4-neon" ())
  in
  (match provider_config_for_binding cfg_v_g4_prov (List.hd cfg_v_g4_prov.bindings) with
   | Ok pc ->
     check (option int) "vertex gemini-4-neon skips provider-level explicit cache TTL" None
       pc.explicit_context_cache_ttl_s
   | Error msg -> fail ("vertex gemini-4-neon under shared provider TTL failed: " ^ msg));
  let cfg_v_g4_model =
    parse_ok (vertex_toml ~step_extra:"explicit-context-cache-ttl-s = 600" ~model_id:"gemini-4-neon" ())
  in
  (match provider_config_for_binding cfg_v_g4_model (List.hd cfg_v_g4_model.bindings) with
   | Error _ -> ()
   | Ok _ -> fail "vertex gemini-4-neon must reject model-level explicit-context-cache-ttl-s");
  (* Non-Gemini provider rejects explicit-context-cache-ttl-s. *)
  let cfg_non_gemini =
    parse_ok
      {|[runtime]
default = "main"
[providers.openai]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com/v1"
explicit-context-cache-ttl-s = 600
[providers.openai.credentials]
type = "inline"
value = "sk-fixture"
[runtime.orders.main]
steps = [{ service = "openai", model = "gpt-5.5" }]
|}
  in
  (match provider_config_for_binding cfg_non_gemini (List.hd cfg_non_gemini.bindings) with
   | Error _ -> ()
   | Ok _ -> fail "non-Gemini provider must reject explicit-context-cache-ttl-s");
  (* Non-positive TTL fails closed at TOML parse time. *)
  match Runtime_toml.parse_string (gemini_toml ~provider_extra:"explicit-context-cache-ttl-s = 0" ~model_id:"gemini-3.8-flash" ()) with
  | Ok _ -> fail "zero explicit-context-cache-ttl-s must fail at TOML parse"
  | Error errors ->
    check bool "zero TTL names provider field" true
      (List.exists (fun (e : Runtime_toml.parse_error) ->
         String.equal e.path "providers.gemini.explicit-context-cache-ttl-s") errors)
;;

let test_ollama_host_env_var_ssot () =
  check string "the Ollama tools read OLLAMA_HOST" "OLLAMA_HOST"
    Tool_local_runtime_ollama.host_env_var;
  let getenv bindings key = List.assoc_opt key bindings in
  let read value =
    Tool_local_runtime_ollama.resolve_server_url
      ~getenv:(getenv [ "OLLAMA_HOST", value ]) ()
  in
  let resolve value =
    match read value with
    | Ok (Some url) -> url
    | Ok None -> failf "OLLAMA_HOST %S read as unset" value
    | Error message -> failf "OLLAMA_HOST %S refused: %s" value message
  in
  check string "bare host:port normalized to http://"
    "http://127.0.0.1:11434" (resolve "127.0.0.1:11434");
  check string "wildcard 0.0.0.0:11434 normalized to loopback IPv4"
    "http://127.0.0.1:11434" (resolve "0.0.0.0:11434");
  check string "wildcard 0.0.0.0 without port uses Ollama's port"
    "http://127.0.0.1:11434" (resolve "0.0.0.0");
  check string "IPv6 wildcard [::]:11434 normalized to loopback IPv4"
    "http://127.0.0.1:11434" (resolve "[::]:11434");
  check string "localhost normalized to loopback IPv4"
    "http://127.0.0.1:11434" (resolve "HTTP://localhost:11434/");
  check string "port-only :11434 expands to loopback IPv4"
    "http://127.0.0.1:11434" (resolve ":11434");
  check string "https scheme preserved and trailing slash stripped"
    "https://ollama.local:11434" (resolve "https://ollama.local:11434/");
  (* No address of its own: an unset variable leaves the choice to
     runtime.toml, and a set but malformed one is refused, never replaced. *)
  check bool "unset OLLAMA_HOST reads as no address" true
    (Tool_local_runtime_ollama.resolve_server_url ~getenv:(getenv []) () = Ok None);
  check bool "legacy OLLAMA_SERVER_URL is not consulted" true
    (Tool_local_runtime_ollama.resolve_server_url
       ~getenv:(getenv [ "OLLAMA_SERVER_URL", "http://legacy.invalid:11434" ]) ()
     = Ok None);
  check bool "blank OLLAMA_HOST reads as unset" true (read "   " = Ok None);
  List.iter
    (fun bad ->
       check bool (Printf.sprintf "malformed OLLAMA_HOST %S is refused" bad) true
         (Result.is_error (read bad)))
    [ "///"; "http://"; "https://"; "http:///"; ":0"; ":abc"; "ftp://127.0.0.1:11434" ]
;;

let () =
  run "runtime_provider_auth_headers"
    [ ( "selected dashboard probe"
      , [ test_case "retained Env probe survives a changed value" `Quick
            (test_dashboard_probe_keeps_selected_env ~replacement:"fixture-replacement-probe-key")
        ; test_case "retained Env probe survives a cleared value" `Quick
            (test_dashboard_probe_keeps_selected_env ~replacement:"")
        ; test_case "probe uses the selected fallback alias" `Quick
            test_dashboard_probe_uses_selected_alias
        ; test_case "probe does not reopen a selected File" `Quick
            test_dashboard_probe_does_not_reopen_selected_file
        ; test_case "probe respects the selected credential requirement" `Quick
            test_dashboard_probe_respects_selected_requirement
        ; test_case "probe refuses missing selection despite a nonempty key" `Quick
            test_dashboard_probe_refuses_missing_selection
        ; test_case "probe uses selected static auth scheme and non-auth headers" `Quick
            test_dashboard_probe_uses_selected_header_fields
        ; test_case "probe preserves selected keyless admission" `Quick
            (test_dashboard_probe_preserves_unrequired_selection ~auth:Snapshot_no_auth)
        ; test_case "probe preserves selected unknown-provider admission" `Quick
            (test_dashboard_probe_preserves_unrequired_selection ~auth:Snapshot_unknown) ] )
    ; ( "selected dispatch credential"
      , [ test_case "keyless selection survives a later keyed declaration" `Quick
            (test_dispatch_auth_catalog_snapshot ~before:Snapshot_no_auth ~after:Snapshot_api_key)
        ; test_case "keyed selection survives a later keyless declaration" `Quick
            (test_dispatch_auth_catalog_snapshot ~before:Snapshot_api_key ~after:Snapshot_no_auth)
        ; test_case "keyed selection survives catalog removal" `Quick
            (test_dispatch_auth_catalog_snapshot ~before:Snapshot_api_key ~after:Snapshot_unknown)
        ; test_case "unknown selection retains existing admission after keyed declaration" `Quick
            (test_dispatch_auth_catalog_snapshot ~before:Snapshot_unknown ~after:Snapshot_api_key)
        ; test_case "missing credential keeps the materialized alias" `Quick
            test_dispatch_auth_alias_snapshot
        ; test_case "fresh alias selection owns its new request and quota scope" `Quick
            test_dispatch_auth_fresh_alias_selection
        ; test_case "selected File admission does not reopen its secret" `Quick
            test_dispatch_auth_selected_file_is_not_reopened ] )
    ; ( "provider_config"
      , [ test_case "parallel policy reaches fresh and resumed provider requests"
            `Quick test_parallel_policy_survives_fresh_resume_and_wire_serialization
        ; test_case "unsupported runtimes refuse parallel policy"
            `Quick test_parallel_policy_rejects_unsupported_runtimes
        ; test_case "parallel policy rejects a wrong-typed value"
            `Quick test_parallel_policy_wrong_type_is_rejected
        ; test_case "parallel policy requires a canonical provider contract"
            `Quick test_parallel_policy_requires_provider_contract
        ; test_case "cache retention requires a provider contract"
            `Quick test_cache_retention_requires_a_provider_contract
        ; test_case "a silent step asks for the cache lifetime of its provider"
            `Quick test_a_silent_step_asks_for_the_cache_lifetime_of_its_provider
        ; test_case "OpenAI Responses cache retention, store, and truncation"
            `Quick test_openai_responses_cache_retention_store_and_truncation
        ; test_case "explicit and catalog Responses paths bind shared dispatch"
            `Quick test_responses_shared_dispatch_materialization
        ; test_case "Gemini explicit-context-cache-ttl-s wiring and Gemini 4 guard"
            `Quick test_gemini_explicit_context_cache_ttl_wiring
        ; test_case "Ollama host env var SSOT and bare host:port normalization"
            `Quick test_ollama_host_env_var_ssot
        ; test_case "provider routing filter requires a provider contract"
            `Quick test_provider_routing_filter_requires_a_provider_contract
        ; test_case "a declared provider reads bare rows only when it serves them"
            `Quick test_declared_provider_reads_bare_rows_only_when_it_serves_them
        ; test_case "the bench anthropic lane sends high with the embedded catalog"
            `Quick test_bench_anthropic_lane_sends_high_with_the_embedded_catalog
        ; test_case
            "runtime binding materialization preserves failure reason"
            `Quick
            test_runtime_of_binding_preserves_failure_reason
        ; test_case
            "dispatch rejects missing declared env credential"
            `Quick
            test_dispatch_rejects_missing_declared_env_credential
        ; test_case
            "dispatch accepts transformed or credential-free provider"
            `Quick
            test_dispatch_accepts_transformed_or_credential_free_provider
        ; test_case
            "dispatch rejects undeclared keyed row"
            `Quick
            test_dispatch_rejects_undeclared_keyed_row
        ; test_case
            "dispatch rejects only the undeclared sibling row"
            `Quick
            test_dispatch_rejects_only_the_undeclared_sibling_row
        ; test_case
            "dispatch accepts auth none row without credentials"
            `Quick
            test_dispatch_accepts_auth_none_row_without_credentials
        ; test_case
            "adapter stamps declared provider id"
            `Quick
            test_adapter_stamps_declared_provider_id
        ; test_case
            "provider-scoped catalog row resolves for declared provider"
            `Quick
            test_provider_scoped_catalog_row_resolves_for_declared_provider
        ; test_case
            "bare catalog row stays fail-closed for declared provider"
            `Quick
            test_bare_catalog_row_stays_fail_closed_for_declared_provider
        ; test_case
            "declared thinking capabilities override catalog"
            `Quick
            test_declared_thinking_capabilities_override_catalog
        ; test_case
            "accepted reasoning efforts declared on the runtime block admit the requested effort"
            `Quick
            test_accepted_reasoning_efforts_declared_on_the_runtime_block_admit_the_requested_effort
        ; test_case
            "max-only runtime capability overrides provider base on wire"
            `Quick
            test_runtime_max_only_capability_overrides_provider_base_on_wire
        ; test_case
            "embedded GLM vision catalog ceiling reaches wire"
            `Quick
            test_embedded_glm_vision_catalog_ceiling_reaches_wire
        ; test_case
            "document declaration reaches catalogued and uncatalogued wire"
            `Quick
            test_document_declaration_reaches_catalogued_and_uncatalogued_wire
        ; test_case
            "native Ollama cannot enable document input"
            `Quick
            test_native_ollama_cannot_enable_document_input
        ; test_case
            "runtime adapter carries auth in api_key only"
            `Quick
            test_runtime_adapter_keeps_auth_out_of_headers
        ; test_case
            "runtime adapter filters TOML auth headers"
            `Quick
            test_runtime_adapter_filters_toml_auth_headers
        ; test_case
            "runtime adapter uses canonical Anthropic headers"
            `Quick
            test_runtime_adapter_uses_canonical_anthropic_headers
        ; test_case
            "runtime TOML rejects blank env credential key"
            `Quick
            test_runtime_toml_rejects_blank_env_credential_key
        ; test_case
            "runtime TOML rejects missing env credential key"
            `Quick
            test_runtime_toml_rejects_missing_env_credential_key
        ; test_case
            "runtime TOML trims env credential key"
            `Quick
            test_runtime_toml_trims_env_credential_key
        ; test_case
            "runtime TOML threads provider connect timeout"
            `Quick
            test_runtime_toml_threads_provider_connect_timeout
        ; test_case
            "runtime TOML rejects invalid exact body deadlines"
            `Quick
            test_runtime_toml_rejects_invalid_exact_body_timeout
        ; test_case
            "runtime TOML rejects wrong-typed exact body deadlines"
            `Quick
            test_runtime_toml_rejects_wrong_typed_exact_body_timeout
        ; test_case
            "runtime TOML threads model sampling config"
            `Quick
            test_runtime_toml_threads_model_sampling_config
        ; test_case
            "declared credential headers never reach provider config"
            `Quick
            test_declared_credential_headers_never_reach_provider_config
        ; test_case
            "runtime TOML rejects non-positive provider connect timeout"
            `Quick
            test_runtime_toml_rejects_non_positive_provider_connect_timeout
        ; test_case
            "runtime TOML rejects wrong-typed provider connect timeout"
            `Quick
            test_runtime_toml_rejects_wrong_typed_provider_connect_timeout
        ; test_case
            "runtime TOML rejects unknown protocol"
            `Quick
            test_runtime_toml_rejects_unknown_protocol
        ; test_case
            "runtime TOML rejects reserved provider and model ids"
            `Quick
            test_runtime_toml_rejects_reserved_provider_ids
        ; test_case
            "runtime TOML rejects obsolete top-level namespaces"
            `Quick
            test_runtime_toml_rejects_obsolete_top_level_namespaces
        ; test_case
            "runtime TOML reads uses-messages-caching capability"
            `Quick
            test_runtime_toml_accepts_messages_caching_capability
        ; test_case
            "runtime adapter materializes Kimi messages-http provider"
            `Quick
            test_runtime_adapter_materializes_kimi_messages_http
        ; test_case
            "runtime adapter rejects unregistered messages-http provider"
            `Quick
            test_runtime_adapter_rejects_unregistered_messages_http
        ; test_case
            "runtime adapter rejects incompatible messages-http registry kind"
            `Quick
            test_runtime_adapter_rejects_incompatible_messages_http_kind
        ; test_case
            "runtime TOML accepts DeepSeek reasoning effort"
            `Quick
            test_runtime_toml_accepts_deepseek_reasoning_effort_capability
        ; test_case
            "runtime TOML accepts GLM Coding Plan capabilities"
            `Quick
            test_runtime_toml_accepts_glm_coding_capability
        ; test_case
            "runtime TOML accepts chat template token thinking"
            `Quick
            test_runtime_toml_accepts_chat_template_token_capability
        ; test_case
            "runtime adapter materializes DeepSeek OpenAI compat"
            `Quick
            test_runtime_adapter_materializes_deepseek_openai_compat
        ; test_case
            "an OpenAI-compatible surface keeps the chat-completions path"
            `Quick
            test_openai_compat_surface_keeps_the_chat_completions_path
        ; test_case "setup-generated Responses account dispatches real HTTP" `Quick test_setup_responses_http_dispatch
        ; test_case
            "catalog Responses models round trip through runtime TOML and HTTP"
            `Quick
            test_openai_responses_round_trip_through_runtime_toml
        ; test_case
            "runtime max_tokens wire omission and explicit override"
            `Quick
            test_runtime_adapter_max_tokens_wire_omission_and_explicit_override
        ; test_case "runtime file credentials materialize or fail safely" `Quick
            test_runtime_adapter_file_credentials
        ; test_case
            "runtime adapter materializes GLM Coding Plan provider"
            `Quick
            test_runtime_adapter_materializes_glm_coding_provider
        ; test_case
            "shared dispatch follows the host account, including aliases and personal credentials"
            `Quick test_shared_dispatch_is_bound_to_the_declared_host_account
        ; test_case
            "runtime adapter threads binding keep-alive and num-ctx"
            `Quick
            test_runtime_adapter_threads_binding_keep_alive_and_num_ctx
        ; test_case
            "runtime adapter leaves keep-alive and num-ctx unset by default"
            `Quick
            test_runtime_adapter_leaves_keep_alive_and_num_ctx_unset_by_default
        ; test_case
            "runtime agent failure without a provider attempt is undispatched"
            `Quick
            test_runtime_agent_failure_without_attempt_is_undispatched
        ; test_case
            "runtime agent context preserves max_tokens intent"
            `Quick
            test_runtime_agent_context_preserves_max_tokens_intent
        ; test_case
            "runtime agent context preserves provider sampling config"
            `Quick
            test_runtime_agent_context_preserves_provider_sampling_config
        ; test_case
            "runtime agent context gives fresh and resumed agents the same options"
            `Quick
            test_runtime_agent_context_fresh_and_resumed_agents_share_options
        ; test_case
            "runtime agent context resume patches stale response_format to base contract"
            `Quick
            test_runtime_agent_context_resume_patches_stale_response_format_to_base_contract
        ; test_case
            "runtime agent context leaves tool_choice unset with tools"
            `Quick
            test_runtime_agent_context_leaves_tool_choice_unset_with_tools
        ; test_case
            "runtime fresh build enforces native context fit"
            `Quick
            test_runtime_agent_fresh_build_enforces_native_context_fit
        ; test_case
            "runtime resume enforces native context fit"
            `Quick
            test_runtime_agent_resume_enforces_native_context_fit
        ; test_case
            "fresh and resumed source changes preserve canonical history"
            `Quick
            test_runtime_source_change_preserves_history
        ; test_case
            "trimmed caller boundaries protect resumed and fresh tool exchanges"
            `Quick
            test_runtime_trimmed_reasoning_boundary
        ; test_case
            "fresh projection precedes measurement and dispatch"
            `Quick
            test_runtime_agent_fresh_projection_precedes_measurement
        ; test_case
            "resumed projection precedes measurement and dispatch"
            `Quick
            test_runtime_agent_resume_projection_precedes_measurement
        ; test_case
            "fresh agent observes exact pre-dispatch serialization"
            `Quick
            test_runtime_agent_fresh_observes_pre_dispatch_serialization
        ; test_case
            "resumed agent observes exact pre-dispatch serialization"
            `Quick
            test_runtime_agent_resume_observes_pre_dispatch_serialization
        ; test_case
            "dashboard runtime provider reachability contracts"
            `Quick
            test_dashboard_runtime_probe_reachability_contracts
        ; test_case
            "runtime probe uses the declared provider healthcheck"
            `Quick
            test_dashboard_runtime_probe_uses_declared_healthcheck
        ; test_case
            "dashboard runtime probe groups models by provider"
            `Quick
            test_dashboard_runtime_probe_groups_models_by_provider
        ; test_case
            "dashboard runtime probe auth header follows the provider kind"
            `Quick
            test_dashboard_runtime_probe_auth_header_follows_provider_kind
        ; test_case
            "dashboard uses the Messages model list path"
            `Quick
            test_dashboard_runtime_probe_uses_messages_model_list
        ; test_case
            "dashboard runtime probe reports Vertex as a stated skip"
            `Quick
            test_dashboard_runtime_probe_vertex_is_a_stated_skip
        ; test_case
            "clock fail-fast raises when idle set without clock (Agent Core contract)"
            `Quick
            test_clock_failfast_returns_typed_error_when_idle_set_without_clock
        ; test_case
            "clock fail-fast opt-out when no idle no clock"
            `Quick
            test_clock_failfast_opt_out_when_no_idle_no_clock
        ; test_case
            "clock fail-fast raises when first-event set without clock (RFC-AC-037)"
            `Quick
            test_clock_failfast_returns_typed_error_when_first_event_set_without_clock
        ; test_case
            "clock fail-fast names idle when both deadlines set"
            `Quick
            test_clock_failfast_names_idle_when_both_deadlines_set
        ] )
    ]
