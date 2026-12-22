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


(* These tests assert on the operator-facing wording, so the typed failure is
   rendered once here instead of at every call below. *)
let load_list_text ~config_path =
  Runtime.load_list ~config_path
  |> Result.map_error (Runtime_config_error.to_diagnostic_text ~config_path)
;;


module Exact_output = Agent_core.Exact_output

let empty_env _name = None

let parse_or_fail content =
  match Keeper_toml_loader.parse_toml content with
  | Ok doc -> doc
  | Error msg -> failf "TOML parse failed: %s" msg

let agent_core_provider_config (runtime : Runtime_instance.t) =
  match runtime.execution with
  | Runtime_execution.Agent_core sealed -> Masc_test_deps.api_config sealed
  | Runtime_execution.Codex_app_server _
  | Runtime_execution.Claude_code _
  | Runtime_execution.Acp _ ->
    failf "runtime %s is not an agent_core provider" runtime.id
;;

let rec repo_root_from dir =
  let dune_project = Filename.concat dir "dune-project" in
  if Sys.file_exists dune_project then dir
  else
    let parent = Filename.dirname dir in
    if String.equal parent dir then
      failf "unable to locate repo root from cwd=%s" (Sys.getcwd ())
    else repo_root_from parent

let repo_root () = repo_root_from (Sys.getcwd ())

type ollama_cloud_case =
  { runtime_id : string
  ; api_name : string
  ; context : int
  ; tools : bool
  ; thinking : bool
  ; vision : bool
  }

let ollama_cloud_seed_cases =
  [ { runtime_id = "ollama_cloud.ollama-cloud-deepseek-v4-1-flash"
    ; api_name = "deepseek-v4.1-flash:1214"
    ; context = 1048576
    ; tools = true
    ; thinking = true
    ; vision = true
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-deepseek-v4-1-flash-none"
    ; api_name = "deepseek-v4.1-flash:1214"
    ; context = 1048576
    ; tools = true
    ; thinking = false
    ; vision = true
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-deepseek-v4-pro"
    ; api_name = "deepseek-v4-pro"
    ; context = 1048576
    ; tools = true
    ; thinking = true
    ; vision = false
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-gemma4-31b"
    ; api_name = "gemma4:31b"
    ; context = 262144
    ; tools = true
    ; thinking = true
    ; vision = true
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-glm-5-2"
    ; api_name = "glm-5.2"
    ; context = 1048576
    ; tools = true
    ; thinking = true
    ; vision = false
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-glm-5-3"
    ; api_name = "glm-5.3"
    ; context = 1048576
    ; tools = true
    ; thinking = true
    ; vision = false
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-glm-5-3-flash"
    ; api_name = "glm-5.3-flash"
    ; context = 1048576
    ; tools = true
    ; thinking = true
    ; vision = true
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-gpt-oss-20b"
    ; api_name = "gpt-oss:20b"
    ; context = 131072
    ; tools = true
    ; thinking = true
    ; vision = false
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-gpt-oss-120b"
    ; api_name = "gpt-oss:120b"
    ; context = 131072
    ; tools = true
    ; thinking = true
    ; vision = false
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-kimi-k3"
    ; api_name = "kimi-k3"
    ; context = 1048576
    ; tools = true
    ; thinking = true
    ; vision = true
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-minimax-m2-7"
    ; api_name = "minimax-m2.7"
    ; context = 196608
    ; tools = true
    ; thinking = true
    ; vision = false
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-mistral-large-3-675b"
    ; api_name = "mistral-large-3:675b"
    ; context = 262144
    ; tools = true
    ; thinking = false
    ; vision = true
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-nemotron-3-nano-30b"
    ; api_name = "nemotron-3-nano:30b"
    ; context = 262144
    ; tools = true
    ; thinking = true
    ; vision = false
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-nemotron-3-super"
    ; api_name = "nemotron-3-super"
    ; context = 262144
    ; tools = true
    ; thinking = true
    ; vision = false
    }
  ; { runtime_id = "ollama_cloud.ollama-cloud-nemotron-3-ultra"
    ; api_name = "nemotron-3-ultra"
    ; context = 262144
    ; tools = true
    ; thinking = true
    ; vision = false
    }
  ]

let has_prefix ~prefix value =
  let prefix_len = String.length prefix in
  String.length value >= prefix_len && String.sub value 0 prefix_len = prefix

let find_runtime runtimes runtime_id =
  List.find_opt
    (fun (runtime : Runtime_instance.t) -> String.equal runtime.id runtime_id)
    runtimes

let assert_ollama_cloud_seed_runtime runtimes case =
  match find_runtime runtimes case.runtime_id with
  | None -> failf "expected Ollama Cloud runtime in seed: %s" case.runtime_id
  | Some runtime ->
    check string (case.runtime_id ^ " api name") case.api_name
      runtime.model.api_name;
    (* The effective window, not the declaration. These cases pinned
       runtime.model.max_context, the runtime.toml override, which holds only
       while it stays under the model's catalog window; above it the resolver
       clamps and the pinned number never reaches anything (#28738). What the
       seed must keep stable is the window the runtime resolves. *)
    check (option int) (case.runtime_id ^ " context") (Some case.context)
      (Runtime_instance.resolve_max_context_of_runtime runtime |> Option.map fst);
    check bool (case.runtime_id ^ " tools") case.tools
      runtime.model.tools_support;
    check (option bool) (case.runtime_id ^ " thinking") (Some case.thinking)
      runtime.model.thinking_support;
    check bool (case.runtime_id ^ " known to provider-qualified AGENT_CORE catalog") true
      (Option.is_some
         (Llm_provider.Provider_config.capabilities_for_config_model
            (agent_core_provider_config runtime)));
    (* "forced tool_choice disabled" is a claim about what this runtime can
       send, and the seed declares supports-tool-choice for none of these
       twenty models. It read false only because an unwritten key parsed as
       false; the ollama wire is what actually disables it. Ask the resolved
       capability, which is what the name always meant (#37435). *)
    (match
       Llm_provider.Provider_config.capabilities_for_config_model
         (agent_core_provider_config runtime)
     with
     | None -> failf "expected resolved capabilities for %s" case.runtime_id
     | Some (resolved : Llm_provider.Capabilities.capabilities) ->
       check bool (case.runtime_id ^ " forced tool_choice disabled") false
         resolved.supports_tool_choice);
    (* Media input is the declaration, not the resolved value: MASC's model
       spec is the SSOT for it and an unwritten media key means no. *)
    (match runtime.model.capabilities with
     | None -> failf "expected capabilities for %s" case.runtime_id
     | Some caps ->
       check (option bool) (case.runtime_id ^ " image input declared")
         (Some case.vision) caps.supports_image_input;
       check (option bool) (case.runtime_id ^ " multimodal input declared")
         (Some case.vision) caps.supports_multimodal_inputs)

let test_runtime_json_not_in_repo_config () =
  let path = Filename.concat (repo_root ()) "config/runtime.json" in
  check bool "retired runtime.json absent" false (Sys.file_exists path)

(* Every binding this repo's runtime.toml names has to be answered by the
   embedded catalog, because nothing else answers. *)
let with_deployment_agent_core_model_catalog f =
  Fun.protect
    ~finally:Llm_provider.Catalog_snapshot.reset
    (fun () ->
       (Llm_provider.Catalog_snapshot.reset ());
       match (Llm_provider.Catalog_snapshot.models (Llm_provider.Catalog_snapshot.current ())) with
       | None -> fail "embedded catalog should load"
       | Some catalog -> f catalog)

let test_deployment_agent_core_model_catalog_covers_live_runpod_mtp () =
  with_deployment_agent_core_model_catalog @@ fun catalog ->
  let runpod_model_id = "qwen36-35b-a3b-mtp" in
  let provider_labels = [ "runpod_mtp"; "vllm-qwen3-mtp" ] in
  let expect_provider_lookup provider_name =
    match
      Llm_provider.Model_catalog.lookup_for_provider
        catalog
        ~provider_name
        ~model_id:(Llm_provider.Model_identifiers.Model_id.of_string_exn runpod_model_id)
    with
    | None ->
      failf
        "expected deployment AGENT_CORE catalog row for provider=%s model=%s"
        provider_name
        runpod_model_id
    | Some entry ->
      check (option string) (provider_name ^ " base") (Some "openai_chat")
        (Option.map Llm_provider.Capability_preset.to_string entry.base_label);
      check (option int) (provider_name ^ " context") (Some 131072)
        entry.max_context_tokens
  in
  let expect_runpod_caps
        name
      (caps : Llm_provider.Capabilities.capabilities)
    =
    check bool (name ^ " tools") true caps.supports_tools;
    check bool (name ^ " tool choice") true caps.supports_tool_choice;
    check bool (name ^ " chat-template thinking") true
      (Llm_provider.Capabilities.(
         caps.thinking_control_format = Chat_template_kwargs))
  in
  List.iter expect_provider_lookup provider_labels;
  List.iter
    (fun provider_label ->
       match
         Llm_provider.Capabilities.for_provider_model_id
           ~wire:None
           ~provider:(Llm_provider.Model_catalog.Declared_provider provider_label)
           ~model_id:runpod_model_id
       with
       | None ->
         failf "expected RunPod qwen3.6 capability lookup for %s" provider_label
       | Some caps -> expect_runpod_caps provider_label caps)
    provider_labels;
  (* Verify both the deployment transport alias and the upstream serving
     contract without bare fallback. *)
  List.iter
    (fun provider_label ->
       let name = "RunPod qwen3.6 gate " ^ provider_label in
       match
         Llm_provider.Capabilities.for_provider_model_id
           ~wire:None
           ~provider:(Llm_provider.Model_catalog.Declared_provider provider_label)
           ~model_id:runpod_model_id
       with
       | None ->
         failf "RunPod qwen3.6 must resolve via gate path (%s)"
           provider_label
       | Some gate_caps -> expect_runpod_caps name gate_caps)
    provider_labels

(* Every GLM row that claims reasoning and native streaming must also name the
   delta field, because a row that leaves [reasoning_streaming_format] out
   resolves to [Default_reasoning_streaming], and for this family the derived
   dialect is [No_streaming_reasoning] -- which makes [Streaming] discard the
   provider's reasoning_content deltas instead of forwarding them. Enumerating
   the catalog rather than naming one model keeps a newly added GLM row from
   re-opening that hole: #26329 declared the field on GLM-5-Turbo only, and the
   sibling GLM rows sat undeclared behind an assertion that could not see
   them. *)
let test_deployment_agent_core_model_catalog_covers_glm_streaming_reasoning () =
  with_deployment_agent_core_model_catalog @@ fun catalog ->
  let glm_rows =
    List.filter
      (fun (entry : Llm_provider.Model_catalog.model_entry) ->
         match entry.provider_name with
         | Some provider_label ->
           String.starts_with ~prefix:"glm-coding" provider_label
         | None -> false)
      (Llm_provider.Model_catalog.model_entries catalog)
  in
  check bool "deployment catalog carries GLM rows" true (glm_rows <> []);
  List.iter
    (fun (entry : Llm_provider.Model_catalog.model_entry) ->
       let provider_label = Option.value entry.provider_name ~default:"" in
       let model_id =
         Llm_provider.Model_identifiers.Model_id.to_string entry.model_id
       in
       let label = provider_label ^ "/" ^ model_id in
       match
         Llm_provider.Capabilities.for_provider_model_id
           ~wire:None
           ~provider:(Llm_provider.Model_catalog.Declared_provider provider_label)
           ~model_id
       with
       | None -> failf "expected deployment GLM capability for %s" label
       | Some caps ->
         if caps.supports_reasoning && caps.supports_native_streaming
         then (
           check bool (label ^ " typed reasoning delta") true
             (Llm_provider.Capabilities.(
                caps.reasoning_streaming_format
                = Delta_reasoning_field "reasoning_content"));
           match
             (Llm_provider.Reasoning_dialect.of_capabilities caps)
               .Llm_provider.Reasoning_dialect.streaming
           with
           | Delta_field "reasoning_content" -> ()
           | No_streaming_reasoning
           | Delta_field _
           | Delta_field_either _
           | Delta_field_and_details _
           | Template_parser ->
             failf "%s resolves to a dialect that drops reasoning deltas" label))
    glm_rows

let test_deployment_agent_core_model_catalog_covers_live_runpod_rtxa6000_gemma () =
  with_deployment_agent_core_model_catalog @@ fun catalog ->
  let model_id = "gemma4-coder-fable5-q4km" in
  let provider_name = "runpod_rtxa6000" in
  (match
     Llm_provider.Model_catalog.lookup_for_provider catalog ~provider_name
       ~model_id:(Llm_provider.Model_identifiers.Model_id.of_string_exn model_id)
   with
   | None ->
     failf
       "expected deployment AGENT_CORE catalog row for provider=%s model=%s"
       provider_name
       model_id
   | Some entry ->
     check (option string) (provider_name ^ " base") (Some "openai_chat")
       (Option.map Llm_provider.Capability_preset.to_string entry.base_label);
     check (option int) (provider_name ^ " context") (Some 262144)
       entry.max_context_tokens);
  match
    Llm_provider.Capabilities.for_provider_model_id
      ~wire:None
      ~provider:(Llm_provider.Model_catalog.Declared_provider "runpod_rtxa6000")
      ~model_id
  with
  | None ->
    failf
      "live RunPod RTX A6000 Gemma runtime must resolve via raw \
       deployment provider gate path"
  | Some caps ->
    check bool "RunPod RTX A6000 Gemma tools" true caps.supports_tools;
    check bool "RunPod RTX A6000 Gemma tool choice" true
      caps.supports_tool_choice;
    check bool "RunPod RTX A6000 Gemma top_k" true caps.supports_top_k;
    check bool "RunPod RTX A6000 Gemma seed" true caps.supports_seed;
    check bool "RunPod RTX A6000 Gemma chat-template token thinking" true
      (Llm_provider.Capabilities.(
         caps.thinking_control_format = Chat_template_token "<|think|>"))

let test_deployment_agent_core_model_catalog_covers_local_gemma4_e2b_qat () =
  with_deployment_agent_core_model_catalog @@ fun catalog ->
  let model_id = "hf.co/unsloth/gemma-4-E2B-it-qat-GGUF:UD-Q4_K_XL" in
  let provider_name = "ollama" in
  (match
     Llm_provider.Model_catalog.lookup_for_provider catalog ~provider_name
       ~model_id:(Llm_provider.Model_identifiers.Model_id.of_string_exn model_id)
   with
   | None ->
     failf
       "expected deployment AGENT_CORE catalog row for provider=%s model=%s"
       provider_name
       model_id
   | Some entry ->
     check (option string) (provider_name ^ " base") (Some "ollama")
       (Option.map Llm_provider.Capability_preset.to_string entry.base_label);
     check (option int) (provider_name ^ " context") (Some 131072)
       entry.max_context_tokens;
     check (option bool) (provider_name ^ " audio input") (Some true)
       entry.supports_audio_input;
     check
       (option string)
       (provider_name ^ " thinking token")
       (Some "<|think|>")
       (match entry.thinking_control_format with
        | Some (Llm_provider.Capabilities.Chat_template_token token) ->
          Some token
        | Some _ | None -> None));
  match
    Llm_provider.Capabilities.for_provider_model_id
      ~wire:None
      ~provider:(Llm_provider.Model_catalog.Declared_provider "ollama")
      ~model_id
  with
  | None -> failf "local Gemma4 E2B QAT must resolve via strict Ollama gate path"
  | Some caps ->
    check (option int) "Local Gemma4 E2B context" (Some 131072)
      caps.max_context_tokens;
    check bool "Local Gemma4 E2B tools" true caps.supports_tools;
    check bool "Local Gemma4 E2B forced tool_choice disabled" false
      caps.supports_tool_choice;
    check bool "Local Gemma4 E2B image input" true caps.supports_image_input;
    check bool "Local Gemma4 E2B audio input" true caps.supports_audio_input;
    check bool "Local Gemma4 E2B chat-template token thinking" true
      (Llm_provider.Capabilities.(
         caps.thinking_control_format = Chat_template_token "<|think|>"));
    check
      (option string)
      "Local Gemma4 E2B thinking token"
      (Some "<|think|>")
      (Llm_provider.Capabilities.thinking_control_token_for_provider_model_id
         ~provider_label:"ollama"
         ~model_id)

let test_deployment_agent_core_model_catalog_preserve_axes_resolve () =
  with_deployment_agent_core_model_catalog @@ fun catalog ->
  let expect_provider_catalog_field
        ~field_name
        ~get
        ~provider_name
        ~model_id
        expected
    =
    match
      Llm_provider.Model_catalog.lookup_for_provider catalog ~provider_name
       ~model_id:(Llm_provider.Model_identifiers.Model_id.of_string_exn model_id)
    with
    | None ->
      failf
        "expected deployment AGENT_CORE catalog row for provider=%s model=%s"
        provider_name
        model_id
    | Some entry ->
      check (option string) (provider_name ^ " " ^ field_name) (Some expected)
        (get entry)
  in
  let expect_request_side_preserve ~provider_name ~model_id =
    expect_provider_catalog_field
      ~field_name:"preserve_thinking_control_format"
      ~get:(fun entry -> entry.preserve_thinking_control_format)
      ~provider_name
      ~model_id
      "chat_template_kwargs_preserve_thinking";
    match
      Llm_provider.Capabilities.for_provider_model_id
        ~wire:None
        ~provider:(Llm_provider.Model_catalog.Declared_provider provider_name)
        ~model_id
    with
    | None ->
      failf "expected AGENT_CORE capabilities for provider=%s model=%s" provider_name model_id
    | Some caps ->
      check bool (provider_name ^ " request-side preserve capability") true
        (Llm_provider.Capabilities.(
           caps.preserve_thinking_control_format
           = Chat_template_kwargs_preserve_thinking))
  in
  let expect_preserve_always_replay ~provider_name ~model_id =
    expect_provider_catalog_field
      ~field_name:"reasoning_replay"
      ~get:(fun entry -> entry.reasoning_replay)
      ~provider_name
      ~model_id
      "preserve_always";
    match
      Llm_provider.Capabilities.for_provider_model_id
        ~wire:None
        ~provider:(Llm_provider.Model_catalog.Declared_provider provider_name)
        ~model_id
    with
    | None ->
      failf "expected AGENT_CORE capabilities for provider=%s model=%s" provider_name model_id
    | Some caps ->
      check bool (provider_name ^ " reasoning replay override") true
        (Llm_provider.Capabilities.(
           caps.reasoning_replay_override = Force_preserve_always))
  in
  let expect_bare_kimi_wire_semantics model_id =
    (match Llm_provider.Model_catalog.lookup catalog (Llm_provider.Model_identifiers.Model_id.of_string_exn model_id) with
     | None -> failf "expected deployment AGENT_CORE catalog row for %s" model_id
     | Some entry ->
       check (option string) (model_id ^ " native base") (Some "kimi")
         (Option.map Llm_provider.Capability_preset.to_string entry.base_label);
       check (option string) (model_id ^ " no catalog replay override") None
         entry.reasoning_replay);
    match Llm_provider.Capabilities.for_model_id model_id with
    | None -> failf "expected AGENT_CORE capabilities for %s" model_id
    | Some caps ->
      check bool (model_id ^ " native no request thinking knob") true
        (Llm_provider.Capabilities.(
           caps.thinking_control_format = No_thinking_control));
      check bool (model_id ^ " native always preserves reasoning") true
        (Llm_provider.Capabilities.(
           caps.preserve_thinking_control_format = Always_preserved_thinking));
      check bool (model_id ^ " native preserves reasoning replay") true
        (Llm_provider.Capabilities.(
           caps.reasoning_replay_override = Force_preserve_always))
  in
  expect_request_side_preserve
    ~provider_name:"runpod_mtp"
    ~model_id:"qwen36-35b-a3b-mtp";
  expect_preserve_always_replay
    ~provider_name:"kimi_coding"
    ~model_id:"k3";
  expect_bare_kimi_wire_semantics "kimi-for-coding"

(* runtime id -> the OpenRouter wire id it dispatches. The ids were probed
   live on 2026-09-10 (evidence/task-openrouter-support/PROBE-SUMMARY.md) and
   2026-09-22 (evidence/task-openrouter-new-models/SUMMARY.md). The generic
   binding test below already requires every seed runtime to resolve a
   catalog row; what this pins is the OpenRouter-specific half the generic
   check cannot see. *)
let reasoning_enabled_in_request request =
  let open Yojson.Safe.Util in
  let reasoning = member "reasoning" request in
  if reasoning = `Null then None else reasoning |> member "enabled" |> to_bool_option
;;

let openrouter_seed_runtimes =
  [ "openrouter.openrouter-claude-opus-5", "anthropic/claude-opus-5"
  ; "openrouter.openrouter-gpt-5-5", "openai/gpt-5.5"
  ; "openrouter.openrouter-gpt-5-6-sol", "openai/gpt-5.6-sol"
  ; "openrouter.openrouter-gemini-3-8-flash", "google/gemini-3.8-flash"
  ; "openrouter.openrouter-grok-4-6", "x-ai/grok-4.6"
  ; "openrouter.openrouter-kimi-k3", "moonshotai/kimi-k3"
  ; "openrouter.openrouter-glm-5-3-flash", "z-ai/glm-5.3-flash"
  ; "openrouter.openrouter-glm-5-3", "z-ai/glm-5.3"
  ; "openrouter.openrouter-deepseek-v4-flash", "deepseek/deepseek-v4-flash"
  ; "openrouter.openrouter-deepseek-v4-1-flash", "deepseek/deepseek-v4.1-flash-1214"
  ; "openrouter.openrouter-deepseek-v4-pro", "deepseek/deepseek-v4-pro"
  ; "openrouter.openrouter-qwen3-8-max", "qwen/qwen3.8-max-0902"
  ; "openrouter.openrouter-claude-fable-5-1", "anthropic/claude-fable-5.1"
  ; "openrouter.openrouter-gpt-6-astra", "openai/gpt-6-astra"
  ; "openrouter.openrouter-gpt-5-6-terra", "openai/gpt-5.6-terra"
  ; "openrouter.openrouter-gpt-5-6-luna", "openai/gpt-5.6-luna"
  ; "openrouter.openrouter-gemini-3-1-pro", "google/gemini-3.1-pro-preview"
  ; "openrouter.openrouter-grok-4-7", "x-ai/grok-4.7"
  ; "openrouter.openrouter-qwen3-8-flash", "qwen/qwen3.8-flash"
  ; "openrouter.openrouter-glm-5-3-flashx", "z-ai/glm-5.3-flashx"
  ; ( "openrouter.openrouter-free-nemotron-3-5-super-vl"
    , "nvidia/nemotron-3.5-super-vl:free" )
  ]

let test_openrouter_seed_runtimes_are_dispatchable () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  match load_list_text ~config_path:path with
  | Error msg -> failf "repo runtime.toml should load: %s" msg
  | Ok (runtimes, _default, _assignments, _media_failover, _lanes) ->
    List.iter
      (fun (runtime_id, api_name) ->
         match find_runtime runtimes runtime_id with
         | None -> failf "expected OpenRouter runtime in seed: %s" runtime_id
         | Some runtime ->
           check string (runtime_id ^ " api name") api_name runtime.model.api_name;
           (* Exercise admission as well as serialization: a body builder alone
              cannot prove the binding reaches dispatch with its declared depth. *)
           let provider_config = agent_core_provider_config runtime in
           let config = { provider_config with
             Llm_provider.Provider_config.enable_thinking = runtime.model.thinking_support } in
           check bool (runtime_id ^ " passes completion admission") true
             (Result.is_ok (Llm_provider.Complete_common.validate_all config));
           let request =
             Llm_provider.Backend_openai.build_request_assoc
               ~config
               ~messages:[ Llm_provider.Types.user_msg "Explain the evidence." ]
               ()
           in
           check
             (option string)
             (runtime_id ^ " sends its declared effort on the wire")
             (Option.map Llm_provider.Reasoning_effort.to_string runtime.model.reasoning_effort)
             Yojson.Safe.Util.(request |> member "reasoning_effort" |> to_string_option);
           (* The provider-scoped row must answer, not the bare
              openai_chat_extended base: the base streams reasoning as plain
              text and would drop gpt-5.5's encrypted item. *)
           (match
              Llm_provider.Provider_config.capabilities_for_config_model
                (agent_core_provider_config runtime)
            with
            | None -> failf "%s resolves no AGENT_CORE capabilities" runtime_id
            | Some caps ->
              check (option bool) (runtime_id ^ " encodes its declared boolean thinking policy")
                (if caps.thinking_control_format = Llm_provider.Capabilities.Reasoning_enabled
                 then runtime.model.thinking_support else None)
                (reasoning_enabled_in_request request);
              check
                bool
                (runtime_id ^ " reads reasoning text and details together")
                true
                (match
                   (Llm_provider.Reasoning_dialect.of_capabilities caps)
                     .Llm_provider.Reasoning_dialect.streaming
                 with
                 | Delta_field_and_details "reasoning" -> true
                 | Delta_field_and_details _
                 | Delta_field _
                 | Delta_field_either _
                 | No_streaming_reasoning
                 | Template_parser -> false)))
      openrouter_seed_runtimes
;;

let test_repo_runtime_bindings_resolve_through_agent_core_provider_config () =
  with_deployment_agent_core_model_catalog @@ fun catalog ->
  (match
     Llm_provider.Model_catalog.lookup_for_provider
       catalog
       ~provider_name:"ollama_cloud"
       ~model_id:(Llm_provider.Model_identifiers.Model_id.of_string_exn "deepseek-v4-pro")
   with
   | None -> fail "expected exact Ollama Cloud deepseek-v4-pro catalog row"
   | Some entry ->
     check string "deepseek pro exact model" "deepseek-v4-pro"
       (Llm_provider.Model_identifiers.Model_id.to_string entry.model_id);
     check (option string) "deepseek pro exact provider" (Some "ollama_cloud")
       entry.provider_name;
     check (option int) "deepseek pro context" (Some 1048576)
       entry.max_context_tokens;
     check (option bool) "deepseek pro tools" (Some true) entry.supports_tools;
     check (option bool) "deepseek pro reasoning" (Some true)
       entry.supports_reasoning;
     check (option bool) "deepseek pro image input" (Some false)
       entry.supports_image_input);
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  match load_list_text ~config_path:path with
  | Error msg -> failf "repo runtime.toml should load: %s" msg
  | Ok
      ( runtimes
      , _default
      , _assignments
      , _media_failover , _lanes ) ->
    check bool "at least one runtime binding" true (List.length runtimes > 0);
    (* Official-client bindings (claude_code/codex/antigravity) carry no
       AGENT_CORE Provider_config by design — the catalog gate skips the same
       three executions. This walk asserts provider-config resolution, so it
       visits the provider-backed bindings only. *)
    let provider_backed =
      List.filter
        (fun (runtime : Runtime_instance.t) ->
           match runtime.execution with
           | Runtime_execution.Agent_core _ -> true
           | Runtime_execution.Codex_app_server _
           | Runtime_execution.Claude_code _
           | Runtime_execution.Acp _ -> false)
        runtimes
    in
    List.iter
      (fun (runtime : Runtime_instance.t) ->
         match
           Llm_provider.Provider_config.capabilities_for_config_model
             (agent_core_provider_config runtime)
         with
         | None ->
           failf
             "runtime binding %s provider/model %s/%s must resolve through its \
              AGENT_CORE Provider_config"
             runtime.id
             (Llm_provider.Provider_config.capability_provider_label
                (agent_core_provider_config runtime))
             (agent_core_provider_config runtime).model_id
         | Some _ ->
           if String.equal runtime.id "ollama_cloud.ollama-cloud-deepseek-v4-pro"
           then
             check
               bool
               "runtime wire controls refine the exact catalog row"
               true
               (Option.is_some
                  (agent_core_provider_config runtime).model_capabilities_override))
      provider_backed

let test_repo_deepseek_thinking_request () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  let runtimes = match load_list_text ~config_path:path with
    | Ok (runtimes, _, _, _, _) -> runtimes
    | Error detail -> fail detail in
  let runtime = match List.find_opt (fun (runtime : Runtime_instance.t) ->
      String.equal runtime.id "deepseek.deepseek-v4-pro") runtimes with
    | Some runtime -> runtime
    | None -> fail "direct DeepSeek seed runtime is missing" in
  check (option bool) "thinking remains enabled by model policy" (Some true) runtime.model.thinking_support;
  let provider_config = agent_core_provider_config runtime in
  List.iter (fun (enabled, effort, expected) ->
    let config = { provider_config with
      Llm_provider.Provider_config.enable_thinking = Some enabled;
      reasoning_effort = effort } in
    let request = Llm_provider.Backend_openai.build_request_assoc
      ~config ~messages:[Llm_provider.Types.user_msg "Explain the evidence."] () in
    let open Yojson.Safe.Util in
    check string "actual Chat Completions thinking toggle" expected
      (request |> member "thinking" |> member "type" |> to_string);
    let expected_effort = Option.map Llm_provider.Reasoning_effort.to_string effort in
    check (option string) "effort stays separate from the toggle" expected_effort
      (request |> member "reasoning_effort" |> to_string_option))
    [true, None, "enabled";
     true, Some Llm_provider.Reasoning_effort.High, "enabled";
     false, None, "disabled"]
;;

let test_repo_deepseek_1214_seed_bindings_are_dispatchable () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  let runtimes = match load_list_text ~config_path:path with
    | Ok (runtimes, _, _, _, _) -> runtimes
    | Error detail -> fail detail in
  let require id = match find_runtime runtimes id with
    | Some runtime -> runtime
    | None -> failf "expected DeepSeek 1214 seed runtime: %s" id in
  let check_admitted id expected_api expected_effort =
    let runtime = require id in
    check string (id ^ " api-name") expected_api runtime.model.api_name;
    let provider_config = agent_core_provider_config runtime in
    let config = { provider_config with
      Llm_provider.Provider_config.enable_thinking = Runtime_schema.thinking_request runtime.model } in
    check bool (id ^ " passes completion admission") true
      (Result.is_ok (Llm_provider.Complete_common.validate_all config));
    check (option string) (id ^ " reasoning effort") expected_effort
      (Option.map Llm_provider.Reasoning_effort.to_string config.reasoning_effort);
    match Llm_provider.Provider_config.capabilities_for_config_model config with
    | None -> failf "%s resolves no AGENT_CORE capabilities" id
    | Some caps ->
      check bool (id ^ " supports image input") true caps.supports_image_input;
      check bool (id ^ " supports multimodal inputs") true caps.supports_multimodal_inputs
  in
  check_admitted "deepseek.deepseek-flash" "deepseek-flash" None;
  check_admitted "opencode_go.opencode-go-deepseek-flash" "deepseek-v4.1-flash" (Some "high");
  check_admitted "ollama_cloud.ollama-cloud-deepseek-v4-1-flash" "deepseek-v4.1-flash:1214" (Some "low");
  check_admitted "openrouter.openrouter-deepseek-v4-1-flash" "deepseek/deepseek-v4.1-flash-1214" (Some "high")
;;

let test_repo_deepseek_nothinking_binding_requests_no_reasoning () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  let runtimes = match load_list_text ~config_path:path with
    | Ok (runtimes, _, _, _, _) -> runtimes
    | Error detail -> fail detail in
  let runtime = match List.find_opt (fun (runtime : Runtime_instance.t) ->
      String.equal runtime.id "ollama_cloud.ollama-cloud-deepseek-v4-1-flash-none") runtimes with
    | Some runtime -> runtime
    | None -> fail "no-thinking DeepSeek seed runtime is missing" in
  let provider_config = agent_core_provider_config runtime in
  check (option string) "no-thinking binding resolves effort none" (Some "none")
    (Option.map Llm_provider.Reasoning_effort.to_string provider_config.reasoning_effort);
  let request = Llm_provider.Backend_openai.build_request_assoc
    ~config:provider_config ~messages:[Llm_provider.Types.user_msg "Explain the evidence."] () in
  let open Yojson.Safe.Util in
  check (option string) "wire carries reasoning_effort none" (Some "none")
    (request |> member "reasoning_effort" |> to_string_option)
;;

let test_unset_thinking_does_not_disable_reasoning_model () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  let env_name = "MASC_KEEPER_ENABLE_THINKING" in
  let old_env = Sys.getenv_opt env_name in
  Fun.protect ~finally:(fun () ->
    Runtime.For_testing.restore runtime_snapshot;
    Unix.putenv env_name (Option.value old_env ~default:"")) @@ fun () ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  (match Runtime.init_default ~config_path:path with
   | Ok () -> () | Error detail -> fail detail);
  let runtime = match Runtime.get_runtime_by_id "kimi_coding.kimi-for-coding" with
    | Some runtime -> runtime | None -> fail "Kimi seed runtime is missing" in
  check (option bool) "omitted model policy remains absent" None runtime.model.thinking_support;
  let provider_config = agent_core_provider_config runtime in
  List.iter (fun (raw, expected) ->
    Unix.putenv env_name raw;
    let fallback = Keeper_config.keeper_enable_thinking () in
    check (option bool) "fleet policy preserves explicitness" expected fallback;
    let policy = Keeper_turn_driver.For_testing.attempt_inference_policy
      ~runtime_id:runtime.id ~fallback_enable_thinking:fallback () in
    check (option bool) "request policy preserves explicitness" expected policy.attempt_enable_thinking;
    let config = { provider_config with
      Llm_provider.Provider_config.enable_thinking = policy.attempt_enable_thinking } in
    let caps = match Llm_provider.Provider_config.capabilities_for_config_model config with
      | Some caps -> caps | None -> fail "Kimi provider capability is missing" in
    let rejection = Llm_provider.Complete_common.thinking_control_request_rejection ~caps config in
    check bool "declared Kimi thinking request is admitted" true (Option.is_none rejection);
    check bool "Kimi completion admission accepts the request" true
      (Result.is_ok (Llm_provider.Complete_common.validate_all config));
    let request = Llm_provider.Backend_openai.build_request_assoc ~config ~messages:[] () in
    let open Yojson.Safe.Util in
    check bool "no invented thinking object" true ((request |> member "thinking") = `Null);
    match expected with
    | None | Some true ->
      check bool "no invented effort" true ((request |> member "reasoning_effort") = `Null)
    | Some false ->
      check (option string) "explicit Kimi disable reaches the wire" (Some "none")
        (request |> member "reasoning_effort" |> to_string_option))
    ["", None; "false", Some false; "true", Some true]
;;

let test_nemotron_seed_uses_declared_boolean_thinking () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  let env_name = "MASC_KEEPER_ENABLE_THINKING" in
  let old_env = Sys.getenv_opt env_name in
  Fun.protect ~finally:(fun () ->
    Runtime.For_testing.restore runtime_snapshot;
    Unix.putenv env_name (Option.value old_env ~default:"")) @@ fun () ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  (match Runtime.init_default ~config_path:path with
   | Ok () -> () | Error detail -> fail detail);
  let runtime = match Runtime.get_runtime_by_id "openrouter.openrouter-free-nemotron-3-5-super-vl" with
    | Some runtime -> runtime | None -> fail "Nemotron seed runtime is missing" in
  check (option bool) "seed still requests thinking" (Some true) runtime.model.thinking_support;
  check bool "seed declares no categorical depth" true (Option.is_none runtime.model.reasoning_effort);
  let provider_config = agent_core_provider_config runtime in
  List.iter (fun (raw, expected_fallback) ->
    Unix.putenv env_name raw;
    let fallback = Keeper_config.keeper_enable_thinking () in
    check (option bool) "fleet thinking policy is read" expected_fallback fallback;
    let policy = Keeper_turn_driver.For_testing.attempt_inference_policy
      ~runtime_id:runtime.id ~fallback_enable_thinking:fallback () in
    check (option bool) "named binding retains its explicit enable" (Some true) policy.attempt_enable_thinking;
    let config = { provider_config with
      Llm_provider.Provider_config.enable_thinking = policy.attempt_enable_thinking } in
    check bool "named Nemotron request passes admission" true
      (Result.is_ok (Llm_provider.Complete_common.validate_all config));
    let request = Llm_provider.Backend_openai.build_request_assoc ~config ~messages:[] () in
    check (option bool) "named binding enables reasoning on the wire" (Some true)
      (reasoning_enabled_in_request request);
    check bool "named binding sends no categorical effort" false
      (List.mem_assoc "reasoning_effort" (Yojson.Safe.Util.to_assoc request)))
    ["", None; "false", Some false; "true", Some true];
  List.iter (fun enabled ->
    let config = { provider_config with Llm_provider.Provider_config.enable_thinking = enabled } in
    check bool "Nemotron omission and disable pass admission" true
      (Result.is_ok (Llm_provider.Complete_common.validate_all config));
    let request = Llm_provider.Backend_openai.build_request_assoc ~config ~messages:[] () in
    check (option bool) "caller boolean policy is preserved" enabled
      (reasoning_enabled_in_request request);
    check bool "omission does not invent a reasoning object" (Option.is_some enabled)
      (List.mem_assoc "reasoning" (Yojson.Safe.Util.to_assoc request)))
    [None; Some false]
;;

(* The bindings a config loads, read while they are the process's runtimes
   and put back after. *)
let with_config_runtimes ?(environment = []) ~label path read =
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  let startup_state = Runtime_startup_state.get () in
  Fun.protect
    ~finally:(fun () ->
      Runtime.For_testing.restore runtime_snapshot;
      Runtime_startup_state.set startup_state)
  @@ fun () ->
  (* A binding's key is read here, once, when the runtime loads it, and the
     exact slot carries that key rather than reading the name again. So the
     credentials a scenario has are the process environment around this load.
     [None] unsets a name the suite's shell may have exported. *)
  let rec with_environment = function
    | [] -> fun f -> f ()
    | (name, value) :: rest ->
      fun f -> Masc_test_deps.with_process_env name value (fun () -> with_environment rest f)
  in
  with_environment environment @@ fun () ->
  match Runtime.init_default ~config_path:path with
  | Error detail -> failf "%s: runtime bindings should initialize: %s" label detail
  | Ok () -> read (Runtime.get_runtimes ())
;;

(* A lane slot names a runtime binding, so the slots a config declares are its
   bindings. The server's own derivation answers which, and this asks it
   instead of keeping a second copy beside it: the copy is how a slot came to
   run on a different wire than the Keeper requests of the same binding
   (#37674). Loading the bindings is what makes them targets, so a binding
   this config disables has no slot here -- the same answer the server
   gives. *)
let declared_targets_of_config_path ?environment ~label path =
  with_config_runtimes ?environment ~label path (fun runtimes ->
    match Runtime.exact_output_targets runtimes with
    | Ok targets -> targets
    | Error refusal -> failf "%s: %s" label (Runtime_account_access.refusal_to_string refusal))
;;

let snapshot_of_config ?environment ~label path =
  match
    Exact_output.load_resolver_snapshot
      ~target_binding_policy:Exact_output.Exclude_unbound_targets
      ~catalog:
        (Exact_output.Embedded_with_targets
           (declared_targets_of_config_path ?environment ~label path))
      ()
  with
  | Ok snapshot -> snapshot
  | Error _ -> failf "%s: embedded catalog plus runtime bindings should load" label
;;

(* `runtime-default-set --setup-lanes` writes the runtime the install wizard
   picked into the exact-output lanes' `slots`. A slot admits against the
   AGENT_CORE catalog, so a wizard choice the catalog has no row for leaves the
   mandatory lanes empty and the server refuses to boot -- what a fresh v0.35.2
   install did on its own default (#35022). *)
let test_repo_seed_wizard_choices_have_an_exact_output_target () =
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  match Runtime_toml.parse_file path with
  | Error errors -> failf "repo runtime.toml should parse: %d error(s)" (List.length errors)
  | Ok (cfg : Runtime_schema.config) ->
    let snapshot = snapshot_of_config ~label:"seed wizard" path in
    let offered =
      List.filter_map
        (fun (provider : Runtime_schema.provider) ->
           if not provider.enabled
           then None
           else (
             match Runtime_wizard_inventory.binding_for_provider cfg provider with
             (* A provider the wizard will not guess a binding for is not a
                choice it can offer, so it owes no target. *)
             | Error _ -> None
             | Ok binding ->
               (match provider.transport with
                (* A CLI runtime is a slot by its runtime id, run by its
                   own client, so the catalog never sees it. *)
                | Runtime_schema.Cli _ -> None
                | Runtime_schema.Http _ -> Some (Runtime_schema.binding_key binding))))
        cfg.providers
    in
    check bool "the seed offers the wizard at least one HTTP runtime" true (offered <> []);
    check
      (list string)
      "every runtime the wizard can pick has a catalog row"
      []
      (List.filter
         (fun runtime_id ->
            match Exact_output.admit_target_ref snapshot runtime_id with
            | Ok (_ : Exact_output.admitted_target) -> false
            | Error _ -> true)
         offered)
;;

let test_deployment_agent_core_model_catalog_modality_priorities_resolve () =
  with_deployment_agent_core_model_catalog @@ fun catalog ->
  let rows =
    List.filter
      (fun (entry : Llm_provider.Model_catalog.model_entry) ->
         Option.is_some entry.modality_priority)
      (Llm_provider.Model_catalog.model_entries catalog)
  in
  check bool "deployment AGENT_CORE catalog has modality priority rows" true (rows <> []);
  List.iter
    (fun (entry : Llm_provider.Model_catalog.model_entry) ->
       match entry.modality_priority with
       | None -> ()
       | Some raw ->
         let expected =
           let model_id =
             Llm_provider.Model_identifiers.Model_id.to_string entry.model_id
           in
           match String.lowercase_ascii (String.trim raw) with
           | "visual_first" | "visual-first" -> Llm_provider.Modality.Visual_first
           | "preserve_input_order" | "preserve-input-order" | "preserve" ->
             Llm_provider.Modality.Preserve_input_order
           | normalized ->
             failf
               "unsupported modality_priority %S (normalized %S) in %s"
               raw
               normalized
               model_id
         in
         let capabilities =
           match entry.provider_name with
           | None ->
             Llm_provider.Capabilities.for_model_id
               (Llm_provider.Model_identifiers.Model_id.to_string entry.model_id)
           | Some provider_label ->
             Llm_provider.Capabilities.for_provider_model_id
               ~wire:None
               ~provider:(Llm_provider.Model_catalog.Declared_provider provider_label)
               ~model_id:
                 (Llm_provider.Model_identifiers.Model_id.to_string entry.model_id)
         in
         (match capabilities with
          | None ->
            failf
              "modality_priority row %s must resolve through deployment AGENT_CORE catalog"
              (Llm_provider.Model_identifiers.Model_id.to_string entry.model_id)
          | Some caps ->
            check
              bool
              (Llm_provider.Model_identifiers.Model_id.to_string entry.model_id
               ^ " modality_priority resolves")
              true
              (caps.modality_priority = expected)))
    rows

(* [reasoning-effort] is the only declared reasoning control official-client
   runtimes have: Keeper_official_client_host.resolve_reasoning_effort rejects
   enable_thinking outright. Asserting the parsed variant rather than "parsing
   succeeded" is what separates a declaration that reached the model spec from
   one that was accepted and dropped. *)
let test_model_reasoning_effort_parses_into_the_typed_variant () =
  let config =
    "[models.probe]\napi-name = \"gpt-6.1-sol\"\nreasoning-effort = \"ultra\"\n"
  in
  match Runtime_toml.parse_string config with
  | Error _ -> fail "a model declaring a known reasoning-effort must parse"
  | Ok parsed ->
    (match parsed.Runtime_schema.models with
     | [ model ] ->
       check
         bool
         "reasoning-effort ultra reaches the model spec as Ultra"
         true
         (model.Runtime_schema.reasoning_effort
          = Some Llm_provider.Reasoning_effort.Ultra)
     | _ -> fail "exactly one model must parse")

let test_model_reasoning_effort_rejects_unknown_value_at_load () =
  let config =
    "[models.probe]\napi-name = \"probe\"\nreasoning-effort = \"turbo\"\n"
  in
  match Runtime_toml.parse_string config with
  | Ok _ -> fail "an unknown reasoning-effort must be rejected at load"
  | Error errors ->
    check
      bool
      "the rejection names the offending value"
      true
      (List.exists
         (fun (e : Runtime_toml.parse_error) ->
            let contains needle =
              let n = String.length needle in
              let rec scan i =
                i + n <= String.length e.message
                && (String.sub e.message i n = needle || scan (i + 1))
              in
              scan 0
            in
            contains "turbo")
         errors)

let test_model_without_reasoning_effort_leaves_it_unset () =
  let config = "[models.probe]\napi-name = \"probe\"\n" in
  match Runtime_toml.parse_string config with
  | Error _ -> fail "a model without reasoning-effort must still parse"
  | Ok parsed ->
    (match parsed.Runtime_schema.models with
     | [ model ] ->
       check
         bool
         "an undeclared reasoning-effort stays None rather than defaulting"
         true
         (model.Runtime_schema.reasoning_effort = None)
     | _ -> fail "exactly one model must parse")

(* What the one service of a text says of its one model. *)
let described_model_spec (config : Runtime_schema.config) =
  match config.orders.services with
  | [ { Runtime_schema.models = [ { Runtime_schema.spec; _ } ]; _ } ] -> spec
  | _ -> fail "exactly one service must describe exactly one model"

let described_probe_config accepted_efforts =
  Printf.sprintf
    {|
[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"

[runtime.services.local.models.probe]
tools-support = true

[runtime.services.local.models.probe.capabilities]
accepted-reasoning-efforts = %s
|}
    accepted_efforts

(* [accepted-reasoning-efforts] answers the pre-dispatch refusal an
   uncatalogued model on a categorical effort wire otherwise gets: the list
   is what the dispatch check reads, so it has to reach the capabilities
   block as the typed ladder rather than as loose strings. *)
let test_model_accepted_reasoning_efforts_parse_into_the_typed_list () =
  let config = described_probe_config {|["low", "high", "max"]|} in
  match Runtime_toml.parse_string config with
  | Error _ -> fail "a capabilities block declaring accepted efforts must parse"
  | Ok parsed ->
    (match (described_model_spec parsed).Runtime_schema.capabilities with
     | None -> fail "the capabilities block must parse"
     | Some caps ->
       check
         bool
         "accepted-reasoning-efforts reaches the capabilities as the typed ladder"
         true
         (caps.Runtime_schema.accepted_reasoning_efforts
          = Some
              [ Llm_provider.Reasoning_effort.Low
              ; Llm_provider.Reasoning_effort.High
              ; Llm_provider.Reasoning_effort.Max ]))

let test_model_accepted_reasoning_efforts_reject_unknown_value_at_load () =
  let config = described_probe_config {|["low", "turbo"]|} in
  match Runtime_toml.parse_string config with
  | Ok _ -> fail "an unknown accepted effort must be rejected at load"
  | Error errors ->
    check
      bool
      "the rejection names the offending value"
      true
      (List.exists
         (fun (e : Runtime_toml.parse_error) ->
            let contains needle =
              let n = String.length needle in
              let rec scan i =
                i + n <= String.length e.message
                && (String.sub e.message i n = needle || scan (i + 1))
              in
              scan 0
            in
            contains "turbo")
         errors)

(* [reasoning-uncontrolled] is the other half of the same declaration: on a
   wire that turns reasoning on when the request carries no control, a row
   either names an effort or says out loud that it rides the provider's own
   default. Saying nothing is what Provider_config refuses, so the parsed
   value has to reach the model spec rather than being accepted and dropped. *)
let test_model_reasoning_uncontrolled_parses_into_the_spec () =
  let config =
    "[models.probe]\napi-name = \"probe\"\nreasoning-uncontrolled = true\n"
  in
  match Runtime_toml.parse_string config with
  | Error _ -> fail "a model declaring reasoning-uncontrolled must parse"
  | Ok parsed ->
    (match parsed.Runtime_schema.models with
     | [ model ] ->
       check
         bool
         "reasoning-uncontrolled true reaches the model spec"
         true
         (Runtime_schema.equal_thinking_control Uncontrolled model.thinking_control)
     | _ -> fail "exactly one model must parse")

let test_model_declaring_both_reasoning_controls_is_rejected () =
  let config =
    "[models.probe]\napi-name = \"probe\"\nreasoning-effort = \"low\"\n\
     reasoning-uncontrolled = true\n"
  in
  match Runtime_toml.parse_string config with
  | Ok _ -> fail "a row declaring both reasoning controls must be refused"
  | Error errors ->
    check
      bool
      "the refusal names the reasoning-uncontrolled key"
      true
      (List.exists
         (fun (e : Runtime_toml.parse_error) ->
            e.path = "models.probe.reasoning-uncontrolled")
         errors)

let test_model_without_reasoning_uncontrolled_stays_silent () =
  let config = "[models.probe]\napi-name = \"probe\"\n" in
  match Runtime_toml.parse_string config with
  | Error _ -> fail "a model without reasoning-uncontrolled must still parse"
  | Ok parsed ->
    (match parsed.Runtime_schema.models with
     | [ model ] ->
       check
         bool
         "an undeclared reasoning-uncontrolled is false, not a declaration"
         true
         (Runtime_schema.equal_thinking_control As_supported model.thinking_control)
     | _ -> fail "exactly one model must parse")

let test_model_with_turn_timeout_fails_to_load () =
  let config = "[models.probe]\napi-name = \"probe\"\nturn-timeout-s = 900.0\n" in
  match Runtime_toml.parse_string config with
  | Error errors ->
    check bool "the unknown model key is named" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String.equal error.path "models.probe.turn-timeout-s")
         errors)
  | Ok _ -> fail "a model row with turn-timeout-s must fail to load"

let test_exact_lane_activity_preserves_configuration () =
  let parse lane body = Runtime_toml.parse_string
    ("[runtime.exact_output_lanes." ^ lane ^ "]\n" ^ body) in
  let one body = match parse "librarian_exact" body with
    | Ok config -> (match config.Runtime_schema.exact_output_lane_decls with
      | [lane] -> lane | _ -> fail "expected one lane")
    | Error _ -> fail "lane activity did not parse" in
  let original = one "slots=[\"slot-b\",\"cli\",\"slot-a\"]\nthinking=false\nmax_output_tokens=123\n" in
  check bool "omission accepts existing configuration" true original.enabled;
  let off = one "enabled=false\nslots=[\"slot-b\",\"cli\",\"slot-a\"]\nthinking=false\nmax_output_tokens=123\n" in
  check bool "disable changes only activity" true
    (Runtime_schema.equal_exact_output_lane_decl {original with enabled=false} off);
  check bool "off can be configured before selecting candidates" false (one "enabled=false\n").enabled;
  List.iter (fun (lane,body) -> match parse lane body with
    | Error _ -> () | Ok _ -> fail "invalid activity accepted")
    ["librarian_exact", "enabled=\"false\"\nslots=[\"slot\"]\n";
     "librarian_exact", "enabled=true\n";
     "librarian_exact", "enabled=false\nslots=[\"duplicate\",\"duplicate\"]\n";
     "board_attention_exact", "enabled=false\nslots=[\"slot\"]\n";
     "hitl_auto_judge", "enabled=false\nslots=[\"slot\"]\n"]
;;

let test_exact_output_lane_config_is_ordered_and_rejects_duplicates () =
  let valid =
    "[runtime.exact_output_lanes.librarian_exact]\nslots = [\"slot-b\", \"slot-a\"]\n"
  in
  (match Runtime_toml.parse_string valid with
   | Error _ -> fail "valid exact-output lane must parse"
   | Ok config ->
     (match config.Runtime_schema.exact_output_lane_decls with
      | [ lane ] ->
        check (list string) "declaration order is preserved"
          [ "slot-b"; "slot-a" ] lane.slot_ids
      | _ -> fail "exactly one exact-output lane must parse"));
  let duplicate =
    "[runtime.exact_output_lanes.librarian_exact]\nslots = [\"slot-a\", \"slot-a\"]\n"
  in
  match Runtime_toml.parse_string duplicate with
  | Error _ -> ()
  | Ok _ -> fail "duplicate exact-output slots must fail config parsing"

(* An exact lane writes every slot in one [slots] list, in walk order, and
   the parser keeps that order whatever the ids name: their kind comes from
   the runtime table at load, not from the key. A [cli_slots] key is refused
   at its own path. *)
let test_exact_output_lane_slots_mix_kinds_in_order () =
  let config =
    "[runtime.exact_output_lanes.hitl_auto_judge]\n\
     slots = [\"antigravity_acp.acp-agy-gemini-3-8-flash-high\", \"slot-a\", \
     \"claude_subscription.claude-opus-5-5\"]\n"
  in
  (match Runtime_toml.parse_string config with
   | Error _ -> fail "a mixed slot list must parse"
   | Ok config ->
     (match config.Runtime_schema.exact_output_lane_decls with
      | [ lane ] ->
        check (list string) "declaration order is preserved"
          [ "antigravity_acp.acp-agy-gemini-3-8-flash-high"
          ; "slot-a"
          ; "claude_subscription.claude-opus-5-5"
          ]
          lane.slot_ids
      | _ -> fail "exactly one exact-output lane must parse"));
  (match Runtime_toml.parse_string "[runtime.exact_output_lanes.hitl_auto_judge]\nslots = []\n" with
   | Error _ -> ()
   | Ok _ -> fail "a lane with no slot must be rejected");
  (match Runtime_toml.parse_string "[runtime.exact_output_lanes.hitl_auto_judge]\n" with
   | Error _ -> ()
   | Ok _ -> fail "a lane table that declares no slots must be rejected");
  match
    Runtime_toml.parse_string
      "[runtime.exact_output_lanes.hitl_auto_judge]\n\
       slots = [\"slot-a\"]\ncli_slots = [\"codex.codex\"]\n"
  with
  | Ok _ -> fail "a cli_slots key must fail config parsing"
  | Error errors ->
    check bool "the cli_slots key is named at its path" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String.equal error.path "runtime.exact_output_lanes.hitl_auto_judge.cli_slots")
         errors)

let test_exact_output_lane_rejects_unknown_key () =
  let config =
    "[runtime.exact_output_lanes.librarian_exact]\n\
     slots = [\"slot-a\"]\n\
     slost = [\"slot-b\"]\n"
  in
  match Runtime_toml.parse_string config with
  | Error errors ->
    check bool "unknown exact-output lane key is named" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String.equal
              error.path
              "runtime.exact_output_lanes.librarian_exact.slost")
         errors)
  | Ok _ -> fail "unknown exact-output lane key must fail config parsing"

(* The Slack poll lane is gone (#60624). An operator's runtime.toml that still
   has its two keys loads, as the Slack Keeper app guide tells them. *)
let test_a_runtime_toml_with_the_slack_poll_keys_loads () =
  let config =
    "[slack]\n\
     enabled = true\n\
     trigger_policy = \"mention_or_thread\"\n\
     poll_enabled = false\n\
     poll_interval_sec = 900\n"
  in
  match Runtime_toml.parse_string config with
  | Ok _ -> ()
  | Error errors ->
    fail
      (String.concat
         ", "
         (List.map (fun (error : Runtime_toml.parse_error) -> error.path) errors))

(* The standalone-lane projection draws one row per [Standalone_lane.t], so a
   table under any other name published and then showed nowhere. *)
let test_exact_output_lane_rejects_unknown_lane_id () =
  let config =
    "[runtime.exact_output_lanes.librarain_exact]\n\
     slots = [\"slot-a\"]\n"
  in
  match Runtime_toml.parse_string config with
  | Error errors ->
    check bool "unknown exact-output lane id is named" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String.equal
              error.path
              "runtime.exact_output_lanes.librarain_exact")
         errors)
  | Ok _ -> fail "unknown exact-output lane id must fail config parsing"

(* RFC operator-quiz §4.3 K1: an add-on lane table takes a built-in lane
   table's keys and rules, loads into the same list, and is never required.
   Before this table had a parser it fell into the [runtime.<profile>] branch
   and was ignored without a word. *)
let test_addon_exact_output_lanes_load_with_builtin_rules () =
  let config =
    "[runtime.exact_output_lanes.librarian_exact]\nslots = [\"slot-a\"]\n\n\
     [runtime.addon_exact_lanes.operator-quiz.author]\nslots = [\"slot-a\", \"rt.x\"]\n\
     max_output_tokens = 8192\n\n\
     [runtime.addon_exact_lanes.operator-quiz.grade]\nenabled = false\nslots = [\"slot-b\"]\n\n\
     [runtime.addon_exact_lanes.\"team.quiz\".author]\nslots = [\"slot-a\"]\n"
  in
  match Runtime_toml.parse_string config with
  | Error errors ->
    failf "add-on lane tables must load: %s"
      (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors))
  | Ok config ->
    let lanes = config.Runtime_schema.exact_output_lane_decls in
    let key (lane : Runtime_schema.exact_output_lane_decl) = Runtime_schema.exact_lane_key lane.owner in
    check (list string) "built-in and add-on lanes load into one list"
      [ "librarian_exact"; "operator-quiz/author"; "operator-quiz/grade"; "team.quiz/author" ]
      (List.map key lanes);
    List.iter (fun (lane : Runtime_schema.exact_output_lane_decl) ->
        check bool (key lane ^ " reads back to its owner") true
          (Runtime_schema.exact_lane_owner_of_key (key lane) = Some lane.owner))
      lanes;
    let find wanted = List.find (fun lane -> key lane = wanted) lanes in
    check (list string) "an add-on lane keeps its slots in order" [ "slot-a"; "rt.x" ]
      (find "operator-quiz/author").slot_ids;
    check (option int) "and its output budget" (Some 8192) (find "operator-quiz/author").max_output_tokens;
    check bool "an add-on lane may be off: none is required" false (find "operator-quiz/grade").enabled;
    check string "a declaration id that is not a bare key is quoted in the table name"
      "runtime.addon_exact_lanes.\"team.quiz\".author"
      (Runtime_schema.exact_lane_table_name (find "team.quiz/author").owner);
    (* The key splits at its last slash, so an output may never hold one. *)
    List.iter (fun (label, declaration_id, output) ->
        check bool (label ^ " cannot be an add-on lane") true
          (Result.is_error (Runtime_schema.addon_lane ~declaration_id ~output)))
      [ "an output with a slash", "a", "b/c"; "a blank declaration id", " ", "author";
        "an upper-case output", "quiz", "Author" ]

let test_curator_models_belong_to_the_actual_installation () =
  let retired = "[runtime.exact_output_lanes.workspace_curator_exact]\nslots = [\"model.http\"]\n" in
  (match Runtime_toml.parse_string retired with
   | Ok _ -> fail "a retained observation cannot configure a builtin model route"
   | Error errors ->
     check bool "the refused table is identified" true
       (List.exists (fun (error : Runtime_toml.parse_error) ->
          String.equal error.path "runtime.exact_output_lanes.workspace_curator_exact") errors));
  let source =
    "[runtime.addon_exact_lanes.\"custom.curator\".classification]\nslots = [\"model.classify\", \"cli.classify\"]\n\n\
     [runtime.addon_exact_lanes.\"custom.curator\".briefing]\nslots = [\"model.brief\", \"cli.brief\"]\n" in
  match Runtime_toml.parse_string source with
  | Error _ -> fail "actual installation output routes must parse"
  | Ok config ->
    let lanes = config.Runtime_schema.exact_output_lane_decls in
    check int "two independent output routes" 2 (List.length lanes);
    List.iter (fun (output,http,cli) ->
      let lane = List.find (fun (lane : Runtime_schema.exact_output_lane_decl) ->
        String.equal (Runtime_schema.exact_lane_key lane.owner) ("custom.curator/" ^ output)) lanes in
      check (list string) "output candidates of both kinds" [http; cli] lane.slot_ids;
      match lane.owner with
      | Runtime_schema.Addon owner ->
        check string "actual installation identity" "custom.curator" owner.declaration_id;
        check string "declared output identity" output owner.output
      | Runtime_schema.Builtin _ -> fail "an Addon output became a builtin route")
      ["classification","model.classify","cli.classify"; "briefing","model.brief","cli.brief"]

let test_addon_exact_output_lane_tables_are_refused_where_wrong () =
  List.iter (fun (label, config, path) ->
      match Runtime_toml.parse_string config with
      | Ok _ -> failf "%s loaded" label
      | Error errors ->
        check bool (label ^ " is named at its table") true
          (List.exists (fun (error : Runtime_toml.parse_error) -> String.equal error.path path) errors))
    [ ( "an unknown key"
      , "[runtime.addon_exact_lanes.quiz.author]\nslots = [\"slot-a\"]\nslost = [\"slot-b\"]\n"
      , "runtime.addon_exact_lanes.quiz.author.slost" )
    ; ( "an output name that is not one"
      , "[runtime.addon_exact_lanes.quiz.Author]\nslots = [\"slot-a\"]\n"
      , "runtime.addon_exact_lanes.quiz.Author" )
    ; ( "an enabled lane with no slot"
      , "[runtime.addon_exact_lanes.quiz.author]\nslots = []\n"
      , "runtime.addon_exact_lanes.quiz.author" )
    ; ( "a declaration with no output"
      , "[runtime.addon_exact_lanes.quiz]\n"
      , "runtime.addon_exact_lanes.quiz" )
    ; ( "an output that is not a table"
      , "[runtime.addon_exact_lanes.quiz]\nauthor = \"slot-a\"\n"
      , "runtime.addon_exact_lanes.quiz.author" )
    ; ( "a scalar in place of the tables"
      , "[runtime]\naddon_exact_lanes = 1\n"
      , "runtime.addon_exact_lanes" ) ]

(* The routing rebirth dropped the lane strategy ADT — a lane is
   ordered by construction — but a [strategy = "ordered"] line survived in the
   seed config and fixtures because the lane parser silently skipped keys it
   did not read. The concrete unknown key here is that purged line, so a
   reintroduction fails this test by name. *)
let test_lane_rejects_unknown_key () =
  let config =
    "[runtime.lanes.default]\n\
     strategy = \"ordered\"\n\
     candidates = [\"local.sample\"]\n"
  in
  match Runtime_toml.parse_string config with
  | Error errors ->
    check bool "unknown lane key is named" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String.equal error.path "runtime.lanes.default.strategy")
         errors)
  | Ok _ -> fail "unknown lane key must fail config parsing"

let test_lane_order_parsing_and_rejection () =
  let lane_order_testable =
    Alcotest.testable Runtime_lane.pp_order Runtime_lane.equal_order
  in
  let valid_config =
    "[runtime.lanes.implicit_fixed]\n\
     candidates = [\"local.a\", \"local.b\"]\n\
     \n\
     [runtime.lanes.explicit_fixed]\n\
     order = \"fixed\"\n\
     candidates = [\"local.a\", \"local.b\"]\n\
     \n\
     [runtime.lanes.spread_pool]\n\
     order = \"spread_by_keeper\"\n\
     candidates = [\"local.a\", \"local.b\"]\n"
  in
  (match Runtime_toml.parse_string valid_config with
   | Error errors ->
     failf "valid lane order config must parse: %s"
       (String.concat "; "
          (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors))
   | Ok cfg ->
     let find_order id =
       match List.find_opt (fun (d : Runtime_schema.lane_decl) -> String.equal d.id id) cfg.lane_decls with
       | Some { steps = [ step ]; _ } -> step.order
       | Some _ -> failf "lane %S is not one step" id
       | None -> failf "expected lane %S" id
     in
     check lane_order_testable "omitted order defaults to Fixed"
       Runtime_lane.Fixed (find_order "implicit_fixed");
     check lane_order_testable "explicit fixed order parses"
       Runtime_lane.Fixed (find_order "explicit_fixed");
     check lane_order_testable "spread_by_keeper order parses"
       Runtime_lane.Spread_by_keeper (find_order "spread_pool"));
  List.iter
    (fun (label, order_line) ->
       let invalid_config =
         Printf.sprintf
           "[runtime.lanes.pool]\n%s\ncandidates = [\"local.a\"]\n"
           order_line
       in
       match Runtime_toml.parse_string invalid_config with
       | Error errors ->
         check bool (label ^ " names runtime.lanes.pool.order") true
           (List.exists
              (fun (error : Runtime_toml.parse_error) ->
                 String.equal error.path "runtime.lanes.pool.order")
              errors)
       | Ok _ -> failf "%s must fail config parsing" label)
    [ "unknown lane order string", "order = \"round_robin\""
    ; "non-string lane order value", "order = true"
    ]

(* A misspelt [tools_support = true] is not [tools-support]; loading it as a
   model without tool support would give the keeper no tools. *)
let test_model_rejects_unknown_key () =
  let config =
    "[models.sample]\n\
     api-name = \"sample-model\"\n\
     tools_support = true\n"
  in
  match Runtime_toml.parse_string config with
  | Error errors ->
    check bool "unknown model key is named" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String.equal error.path "models.sample.tools_support")
         errors)
  | Ok _ -> fail "unknown model key must fail config parsing"

(* A [models.X].max-context above the model's catalog window resolves to the
   catalog number with source Override_clamped_by_capability: the declaration
   is clamped away and reaches nothing. Two shipped runtimes carried one, and
   one of them — glm-coding.glm-5-turbo, declaring 203000 against a catalog
   window of 200000 — was cited in #28737 as this model's context window while
   the number in effect was the catalog's (#28738).

   The clamp itself stays — it is the safe direction if the catalog ever
   shrinks under a deployment's override. What must not ship is a declaration
   that reads as authoritative and is not. This drives the real resolver over
   the real config rather than reading the file as text. *)
let test_repo_runtime_toml_declares_no_clamped_max_context () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  match load_list_text ~config_path:path with
  | Error msg -> failf "repo runtime.toml should load: %s" msg
  | Ok (runtimes, _default, _assignments, _media_failover, _lanes) ->
    (* Shared seed model descriptions must resolve these windows from their
       provider binding. Operator overrides remain covered separately by the
       below-cap and above-cap scenarios. *)
    List.iter
      (fun (runtime_id, provider_stated_context) ->
        match find_runtime runtimes runtime_id with
        | None -> failf "expected catalog-derived seed runtime: %s" runtime_id
        | Some runtime ->
          check (option int) (runtime_id ^ " has no duplicated seed override")
            None runtime.model.max_context;
          let catalog_context =
            match Llm_provider.Provider_config.capabilities_for_config_model
                (agent_core_provider_config runtime) with
            | Some caps -> caps.max_context_tokens
            | None -> failf "missing provider catalog entry: %s" runtime_id
          in
          check (option int) (runtime_id ^ " matches provider metadata")
            (Some provider_stated_context) catalog_context;
          check (option (pair int string)) (runtime_id ^ " uses its provider catalog")
            (Option.map (fun n -> n, "capability") catalog_context)
            (Runtime_instance.resolve_max_context_of_runtime runtime
             |> Option.map (fun (n, source) -> n, Runtime_instance.max_context_source_to_string source)))
      [ "deepseek.deepseek-flash", 1048576
      ; "deepseek.deepseek-v4-flash", 1048576
      ; "kimi_coding.kimi-for-coding", 1048576
      ; "ollama_cloud.ollama-cloud-deepseek-v4-1-flash", 1048576
      ; "ollama_cloud.ollama-cloud-deepseek-v4-pro", 1048576
      ; "ollama_cloud.ollama-cloud-glm-5-2", 1048576
      ; "ollama_cloud.minimax-m3", 512000
      ];
    let clamped =
      List.filter_map
        (fun (rt : Runtime_instance.t) ->
           match Runtime_instance.resolve_max_context_of_runtime rt with
           | Some (effective, (Runtime_instance.Override_clamped_by_capability
               | Runtime_instance.Provider_override_clamped_by_capability
               | Runtime_instance.Binding_override_clamped_by_capability)) ->
             Some
               (Printf.sprintf
                  "%s declares %s and the catalog gives %d"
                  rt.Runtime_instance.id
                  (match rt.binding.max_context, rt.provider.max_context, rt.model.max_context with
                   | Some declared, _, _ | None, Some declared, _
                   | None, None, Some declared -> string_of_int declared
                   | None, None, None -> "<none>")
                  effective)
           | Some (_, (Runtime_instance.Override | Runtime_instance.Capability
               | Runtime_instance.Provider_override | Runtime_instance.Binding_override))
           | None -> None)
        runtimes
    in
    check (list string)
      "no shipped runtime declares a max-context its model cannot take"
      []
      (List.sort String.compare clamped)

(* Both the self-hosted server templates (llama.cpp, vLLM, MLX) and the official
   client examples ship commented out. A provider declared as live TOML has to be
   fully enabled with a concrete binding or the install wizard refuses it
   ("has no concrete runtime binding"), and none of these servers exists on a
   fresh install. Commented TOML is never parsed, so without a gate the examples
   rot in place and the operator finds out months later. Both tests below
   uncomment one region and drive the real resolver over the result.

   A region runs from its declaration to the first live TOML line after it. Only
   lines that look like TOML get uncommented; the prose around them stays put. *)
(* Anchor examples at their actual commented declarations, not editorial
   headings. Materialized runtime IDs and capabilities below remain the gate. *)
let self_hosted_example_marker = "[providers.llama_server]"
(* The official clients ship declared, not commented —
   [test_official_client_declarations_load] gates them from the plain seed. *)

let uncomment_example_region ~(marker : string) (content : string) : string =
  let rec walk acc inside = function
    | [] -> List.rev acc
    | line :: rest ->
      let inside =
        inside
        || (String.equal (String.trim line) ("# " ^ marker))
      in
      if not inside
      then walk (line :: acc) false rest
      else if String.equal (String.trim line) ""
      then walk (line :: acc) true rest
      else if String.length line > 0 && line.[0] <> '#'
      then (* first live TOML line ends the region; the rest is verbatim *)
        List.rev_append acc (line :: rest)
      else (
        let body =
          if String.length line >= 2 && String.equal (String.sub line 0 2) "# "
          then String.sub line 2 (String.length line - 2)
          else if String.equal line "#"
          then ""
          else line
        in
        (* A table header, or a bare key followed by " = ". Requiring the key to
           be space-free keeps prose that happens to quote an assignment
           mid-sentence from being uncommented into the middle of a document. *)
        let looks_like_toml =
          (String.length body > 0 && body.[0] = '[')
          ||
          match String.index_opt body '=' with
          | Some i when i >= 2 && body.[i - 1] = ' ' ->
            let key = String.sub body 0 (i - 1) in
            String.length key > 0 && not (String.contains key ' ')
          | Some _ | None -> false
        in
        walk ((if looks_like_toml then body else line) :: acc) true rest)
  in
  String.concat "\n" (walk [] false (String.split_on_char '\n' content))
;;

let seed_runtime_toml () =
  let seed_path = Filename.concat (repo_root ()) "config/runtime.toml" in
  let ic = open_in_bin seed_path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () -> really_input_string ic (in_channel_length ic))
;;

let with_uncommented_seed ~marker f =
  let content = seed_runtime_toml () in
  if not
       (List.exists
          (fun line -> String.equal (String.trim line) ("# " ^ marker))
          (String.split_on_char '\n' content))
  then failf "commented provider declaration is missing: %s" marker;
  let path = Filename.temp_file "seed_example_" ".toml" in
  Fun.protect
    ~finally:(fun () ->
       try Sys.remove path with
       | _ -> ())
    (fun () ->
       let oc = open_out path in
       output_string oc (uncomment_example_region ~marker content);
       close_out oc;
       match load_list_text ~config_path:path with
       | Error msg ->
         failf "uncommented example region should load (%s): %s" marker msg
       | Ok (runtimes, _default, _assignments, _media_failover, _lanes) -> f runtimes)
;;

(* The three self-hosted stacks disagree on exactly the features a keeper turn
   depends on, and none of them has a catalog row, so each lands in
   runtime_adapter's no-catalog branch where the runtime.toml block is the whole
   declaration. That is what makes these assertions meaningful rather than a
   readback of the catalog. *)
let self_hosted_template_cases =
  [ ( "llama_server.llama-server-local"
    , 262144
      (* measured on llama.cpp build 10180: json_schema honoured exactly, two
         tool calls in one turn, tool_choice "required" answered in prose *)
    , true (* structured output *)
    , false (* required tool choice *)
    , true (* parallel tool calls *) )
  ; ( "vllm.vllm-served-model"
    , 262144
      (* vLLM docs: "required" rides the structured-outputs backend; parallel
         tool calls are parser- and model-dependent, so the row does not claim
         them *)
    , true
    , true
    , false )
  ; ( "mlx_server.mlx-served-model"
    , 262144
      (* mlx_lm.server takes no tool_choice and validates no JSON schema *)
    , false
    , false
    , false )
  ]
;;

let test_self_hosted_templates_resolve_when_enabled () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  with_uncommented_seed ~marker:self_hosted_example_marker
  @@ fun runtimes ->
  List.iter
    (fun (runtime_id, context, structured, required_choice, parallel_calls) ->
       match
         List.find_opt
           (fun (rt : Runtime_instance.t) -> String.equal rt.Runtime_instance.id runtime_id)
           runtimes
       with
       | None -> failf "uncommenting the example did not produce runtime %s" runtime_id
       | Some runtime ->
         (match
            Llm_provider.Provider_config.capabilities_for_config_model
              (agent_core_provider_config runtime)
          with
          | None -> failf "%s must resolve capabilities without a catalog row" runtime_id
          | Some caps ->
            check (option int) (runtime_id ^ " context") (Some context)
              caps.max_context_tokens;
            check bool (runtime_id ^ " structured output") structured
              caps.supports_structured_output;
            check bool (runtime_id ^ " required tool choice") required_choice
              caps.supports_required_tool_choice;
            check bool (runtime_id ^ " parallel tool calls") parallel_calls
              caps.supports_parallel_tool_calls))
    self_hosted_template_cases
;;

(* Tinker shares the uncommented region but is hosted and has AGENT_CORE
   catalog rows, so its template states no capability. The binding has to land
   on the catalog row, which is the opposite of what the self-hosted cases
   above check. *)
let test_tinker_template_binds_the_catalog_row () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  with_uncommented_seed ~marker:self_hosted_example_marker
  @@ fun runtimes ->
  let runtime_id = "tinker.tinker-inkling-2-small" in
  match
    List.find_opt
      (fun (rt : Runtime_instance.t) -> String.equal rt.Runtime_instance.id runtime_id)
      runtimes
  with
  | None -> failf "uncommenting the example did not produce runtime %s" runtime_id
  | Some runtime ->
    (match
       Llm_provider.Provider_config.capabilities_for_config_model
         (agent_core_provider_config runtime)
     with
     | None -> failf "%s must resolve the catalog row" runtime_id
     | Some caps ->
       check (option int) (runtime_id ^ " context") (Some 1_048_576) caps.max_context_tokens;
       check bool (runtime_id ^ " structured output") false
         caps.supports_structured_output)
;;

(* The three official clients ship as live declarations now — they were
   commented examples when this gate was written, uncommented by hand before
   anything parsed them. Loading the plain seed parses every one: a stale
   command name, a missing required provider field, or a key the parser no
   longer takes fails here. *)
let test_official_client_declarations_load () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  match load_list_text ~config_path:path with
  | Error msg -> failf "repo runtime.toml should load: %s" msg
  | Ok (runtimes, _default, _assignments, _media_failover, _lanes) ->
    let ids = List.map (fun (rt : Runtime_instance.t) -> rt.Runtime_instance.id) runtimes in
    List.iter
      (fun expected ->
         if not (List.exists (String.equal expected) ids)
         then failf "the official-client declarations did not produce %s" expected)
      [ "claude_code.claude-code-sonnet"
      ; "claude_code.claude-code-opus-5-5-high"
      ; "codex_subscription.codex-gpt-6-2-sol"
      ; "codex_subscription.codex-gpt-6-3-astra-high"
      ; "antigravity_acp.acp-agy-gemini-4-argon-high"
      ; "antigravity_acp.acp-agy-gemini-4-carbon-high"
      ; "antigravity_acp.acp-agy-gemini-4-hydrogen-xhigh"
      ; "antigravity_acp.acp-agy-gemini-3-8-flash-high"
      ]
;;

(* The capability probe on 2026-08-13 sent 36 requests to the kimi_coding
   models and all 36 came back carrying thinking while nothing declared it, so
   every one logged Thinking_returned_but_declared_unsupported (#28457). Two of
   those three models have since left the catalog entirely; this is the one
   that remains, and the declaration is what stops the drift from returning.
   The label is the one runtime.toml binds. *)
let test_kimi_for_coding_declares_the_reasoning_it_returns () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  match
    Llm_provider.Capabilities.for_provider_model_id
      ~wire:None
      ~provider:(Llm_provider.Model_catalog.Declared_provider "kimi_coding")
      ~model_id:"kimi-for-coding"
  with
  | None -> fail "kimi-for-coding missing from the deployment catalog"
  | Some caps ->
    check bool "declares reasoning" true
      caps.Llm_provider.Capabilities.supports_reasoning

(* For a model the catalog names, [Runtime_adapter] forwards output/reasoning
   controls and native document admission from [models.<id>.capabilities].
   The other media flags travel through
   [Runtime_agent.apply_runtime_model_input_capabilities]. The flags paired
   below remain catalog decisions (#37435).

   Every field of [Runtime_schema.model_capabilities] is bound by name so that a
   new field cannot join the record without this list being read again.
   Declared and resolved are spelled on one line each, because a pair that reads
   one field and compares another is the defect this case exists to find. *)
let catalog_decided_capability_pairs
      (declared : Runtime_schema.model_capabilities)
      (resolved : Llm_provider.Capabilities.capabilities)
  : (string * bool option * bool) list
  =
  let { Runtime_schema.max_output_tokens = _
      ; supports_tool_choice
      ; supports_required_tool_choice
      ; supports_named_tool_choice
      ; supports_parallel_tool_calls
      ; thinking_control_format = _
      ; declared_thinking_control_format = _
      ; accepted_reasoning_efforts = _
      ; anthropic_thinking_control = _
      ; reasoning_streaming_format = _
      ; supports_image_input = _
      ; supports_document_input = _
      ; supports_audio_input = _
      ; supports_video_input = _
      ; supports_multimodal_inputs = _
      ; supports_response_format_json
      ; supports_structured_output
      ; supports_system_prompt
      ; supports_assistant_prefill
      ; supports_prompt_caching
      ; supports_top_k
      ; supports_min_p
      ; supports_seed
      ; emits_usage_tokens
      }
    =
    declared
  in
  [ "supports-tool-choice", supports_tool_choice, resolved.supports_tool_choice
  ; ( "supports-required-tool-choice"
    , supports_required_tool_choice
    , resolved.supports_required_tool_choice )
  ; ( "supports-named-tool-choice"
    , supports_named_tool_choice
    , resolved.supports_named_tool_choice )
  ; ( "supports-parallel-tool-calls"
    , supports_parallel_tool_calls
    , resolved.supports_parallel_tool_calls )
  ; ( "supports-response-format-json"
    , supports_response_format_json
    , resolved.supports_response_format_json )
  ; ( "supports-structured-output"
    , supports_structured_output
    , resolved.supports_structured_output )
  ; "supports-system-prompt", supports_system_prompt, resolved.supports_system_prompt
  ; "supports-assistant-prefill", supports_assistant_prefill, resolved.supports_assistant_prefill
  ; "supports-prompt-caching", supports_prompt_caching, resolved.supports_prompt_caching
  ; "supports-top-k", supports_top_k, resolved.supports_top_k
  ; "supports-min-p", supports_min_p, resolved.supports_min_p
  ; "supports-seed", supports_seed, resolved.supports_seed
  ; "emits-usage-tokens", emits_usage_tokens, resolved.emits_usage_tokens
  ]

(* The seed writes none of those twelve. A count of zero is the weakest kind of
   assertion on its own — a walk that reached nothing produces the same zero —
   so the models below are named as proof that the walk arrived. Both keep a
   [capabilities] block the catalog answers for, so losing either means the
   catalog stopped being installed or the branch stopped being taken, not that
   the seed got tidier. *)
let seed_catalog_decided_capability_lines = 0

let seed_models_whose_capabilities_the_catalog_decides = [ "glm-5-3-flash"; "minimax-m3" ]

(* Prints every seed line that writes one of the twelve next to the value the
   runtime resolves, and fails when the two disagree. A disagreement is not a
   line to delete: it is a declaration losing an argument with the catalog,
   which is either a defect or a deliberate override, and both want reading
   before anything is removed. *)
let test_seed_catalog_decided_capability_keys_agree_with_the_catalog () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  let runtimes =
    match load_list_text ~config_path:path with
    | Ok (runtimes, _, _, _, _) -> runtimes
    | Error detail -> fail detail
  in
  let written = ref 0 in
  let visited = ref [] in
  let disagreements = ref [] in
  List.iter
    (fun (runtime : Runtime_instance.t) ->
       match runtime.execution, runtime.model.capabilities with
       | Runtime_execution.Agent_core _, None
       | ( ( Runtime_execution.Codex_app_server _
           | Runtime_execution.Claude_code _
           | Runtime_execution.Acp _ )
         , _ ) -> ()
       | Runtime_execution.Agent_core sealed, Some declared ->
         let config = Masc_test_deps.api_config sealed in
         let provider_label =
           match config.Llm_provider.Provider_config.provider_id with
           | Some label -> label
           | None -> failf "%s: an agent_core seed binding without a provider id" runtime.id
         in
         (* The adapter's own lookup, argument for argument: the branch that
            drops the twelve is the one a model row answers. A provider preset
            alone takes every key the block writes. *)
         (match
            Llm_provider.Capabilities.request_policy_catalog_answer
              (Llm_provider.Capabilities.resolve_snapshot_request_policy
                 ~snapshot:(Llm_provider.Catalog_snapshot.current ())
                 ~wire:config.Llm_provider.Provider_config.kind
                 ~provider_id:provider_label
                 ~model_id:config.Llm_provider.Provider_config.model_id)
          with
          | Llm_provider.Capabilities.Provider_preset _
          | Llm_provider.Capabilities.No_catalog_answer -> ()
          | Llm_provider.Capabilities.Model_row _ ->
            visited := runtime.model.id :: !visited;
            (match Llm_provider.Provider_config.capabilities_for_config_model config with
             | None ->
               failf "%s: no resolved capabilities for a catalogued model" runtime.id
             | Some resolved ->
               List.iter
                 (fun (key, declared_value, resolved_value) ->
                    match declared_value with
                    | None -> ()
                    | Some declared_value ->
                      incr written;
                      Printf.printf
                        "seed %s [models.%s.capabilities].%s: declared %b, resolved %b%s\n"
                        runtime.id
                        runtime.model.id
                        key
                        declared_value
                        resolved_value
                        (if Bool.equal declared_value resolved_value
                         then ""
                         else "  <- DISAGREES");
                      if not (Bool.equal declared_value resolved_value)
                      then
                        disagreements
                        := Printf.sprintf
                             "%s.%s (declared %b, resolved %b)"
                             runtime.model.id
                             key
                             declared_value
                             resolved_value
                           :: !disagreements)
                 (catalog_decided_capability_pairs declared resolved))))
    runtimes;
  List.iter
    (fun model_id ->
       check bool
         (Printf.sprintf "walked the catalogued capabilities block of %s" model_id)
         true
         (List.exists (String.equal model_id) !visited))
    seed_models_whose_capabilities_the_catalog_decides;
  check int
    "seed lines writing a key the catalog row decides"
    seed_catalog_decided_capability_lines
    !written;
  match List.rev !disagreements with
  | [] -> ()
  | disagreements ->
    failf
      "%d seed declaration(s) disagree with the catalog and must be read, not removed: %s"
      (List.length disagreements)
      (String.concat "; " disagreements)

let test_seed_codex_profiles_preserve_advertised_efforts () =
  let module Effort = Llm_provider.Reasoning_effort in
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  match load_list_text ~config_path:path with
  | Error msg -> failf "repo runtime.toml should load: %s" msg
  | Ok (runtimes, _, _, _, _) ->
    let cases =
      List.map
        (fun effort ->
           "codex-gpt-6-3-astra-" ^ Effort.to_string effort, "gpt-6.3-astra", effort)
        [ Effort.Low; Effort.Medium; Effort.High ]
    in
    List.iter
      (fun (profile, api_name, effort) ->
         let runtime_id = "codex_subscription." ^ profile in
         match find_runtime runtimes runtime_id with
         | None -> failf "seed lacks selectable Codex profile %s" runtime_id
         | Some runtime ->
           check (option string) (runtime_id ^ " preserves configured effort")
             (Some (Effort.to_string effort)) (Option.map Effort.to_string runtime.model.reasoning_effort);
           (match runtime.model.capabilities with
            | Some caps -> check (option bool) (runtime_id ^ " takes images")
                (Some true) caps.supports_image_input
            | None -> failf "seed profile %s has no image declaration" runtime_id);
           match runtime.execution with
           | Runtime_execution.Codex_app_server cfg ->
             check (option string) (runtime_id ^ " selects the model") (Some api_name) cfg.model
           | Runtime_execution.Agent_core _ | Runtime_execution.Claude_code _
           | Runtime_execution.Acp _ ->
             failf "seed profile %s is not a Codex app-server runtime" runtime_id)
      cases
;;

let test_repo_runtime_toml_loads () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  check bool "repo runtime.toml present" true (Sys.file_exists path);
  match load_list_text ~config_path:path with
  | Error msg -> failf "repo runtime.toml should load: %s" msg
  | Ok
      ( runtimes
      , default
      , assignments
      , media_failover
      , lanes ) ->
    check bool "at least one runtime" true (List.length runtimes > 0);
    check string "default runtime" "ollama_cloud.ollama-cloud-glm-5-3-flash"
      default.Runtime_instance.id;
    (match Runtime_toml.parse_file path with
     | Error _ -> fail "repo runtime.toml exact-output lanes must parse"
     | Ok config ->
let lane_signatures =
  config.exact_output_lane_decls
  |> List.map (fun (lane : Runtime_schema.exact_output_lane_decl) ->
    (Runtime_schema.exact_lane_key lane.owner), lane.slot_ids)
  |> List.sort (fun (left, _) (right, _) -> String.compare left right)
in
check
  (list string)
  "public seed exact-output lane ids"
  [ "board_attention_exact"
  ; "hitl_auto_judge"
  ; "librarian_exact"
  ; "librarian_memory"
  ; "verifier_exact"
  ]
  (List.map fst lane_signatures);
check
  (list (pair string (list string)))
  "Board exact-output lanes and opaque slot order"
  [ ( "board_attention_exact"
    , [ "glm-coding.glm-5-4"; "ollama_cloud.ollama-cloud-deepseek-v4-1-flash" ] )
  ; ( "hitl_auto_judge"
    , [ "glm-coding.glm-5-4"; "ollama_cloud.ollama-cloud-deepseek-v4-1-flash" ] )
  ]
  (List.filter
     (fun (lane_id, _) ->
       String.equal lane_id "board_attention_exact"
       || String.equal lane_id "hitl_auto_judge")
     lane_signatures);
(* The completion-authority judgement lane is the single
   provider-selection SSOT and failover follows declaration order. *)
check
  (option (list string))
  "verifier_exact slot order is frozen"
  (Some [ "glm-coding.glm-5-4"; "ollama_cloud.ollama-cloud-deepseek-v4-1-flash" ])
  (match
     List.find_opt
       (fun (lane_id, _) -> String.equal lane_id "verifier_exact")
       lane_signatures
   with
   | Some (_, slot_ids) -> Some slot_ids
   | None -> None);
List.iter
  (fun (lane : Runtime_schema.exact_output_lane_decl) ->
     check bool
       (Printf.sprintf "%s has at least one target" (Runtime_schema.exact_lane_key lane.owner))
       true
       (not (List.is_empty lane.slot_ids)))
  config.exact_output_lane_decls);
    check (option (float 0.0)) "Ollama Cloud connect timeout override"
      (Some 600.0)
      (agent_core_provider_config default).connect_timeout_s;
    check int "public seed has no keeper assignments" 0
      (List.length assignments);
    check int "Ollama Cloud canonical seed count"
      (List.length ollama_cloud_seed_cases)
      (List.length
         (List.filter
            (fun (runtime : Runtime_instance.t) ->
               has_prefix ~prefix:"ollama_cloud.ollama-cloud-" runtime.id)
            runtimes));
    List.iter
      (assert_ollama_cloud_seed_runtime runtimes)
      ollama_cloud_seed_cases;
    check bool "retired Ollama Cloud Flash absent from seed" true
      (Option.is_none
         (find_runtime runtimes "ollama_cloud.ollama-cloud-deepseek-v4-flash"));
    (match
       List.find_opt
         (fun (runtime : Runtime_instance.t) ->
            String.equal runtime.id "deepseek.deepseek-v4-pro")
         runtimes
     with
     | None -> fail "expected DeepSeek Pro runtime in seed"
     | Some runtime ->
       check (option (float 0.0)) "DeepSeek keeps AGENT_CORE connect timeout default"
         None
         (agent_core_provider_config runtime).connect_timeout_s;
       (match
          Llm_provider.Provider_config.capabilities_for_config_model
            (agent_core_provider_config runtime)
        with
        | Some (resolved : Llm_provider.Capabilities.capabilities) ->
          check bool "DeepSeek Pro structured output disabled" false
            resolved.supports_structured_output
        | None -> fail "expected DeepSeek Pro resolved capabilities"));
    (match
       List.find_opt
         (fun (runtime : Runtime_instance.t) ->
            String.equal runtime.id "deepseek.deepseek-v4-flash")
         runtimes
     with
     | None -> fail "expected DeepSeek Flash runtime in seed"
     | Some runtime ->
       (* This asserted "disabled" and passed, but the seed declares nothing
          for it and the catalog row says supports_structured_output = true.
          It was reading the declaration, which an unwritten key forced to
          false, so the assertion was the opposite of what this binding does
          (#37435). The behaviour the name claims is the resolved one. *)
       (match
          Llm_provider.Provider_config.capabilities_for_config_model
            (agent_core_provider_config runtime)
        with
        | Some (resolved : Llm_provider.Capabilities.capabilities) ->
          check bool "DeepSeek Flash structured output enabled by its catalog row"
            true resolved.supports_structured_output;
          check (option bool) "the seed declares nothing for it" None
            (Option.bind runtime.model.capabilities (fun (caps :
               Runtime_schema.model_capabilities) -> Some caps.supports_structured_output)
             |> Option.join)
        | None -> fail "expected DeepSeek Flash resolved capabilities"));
    (match
       List.find_opt
         (fun (runtime : Runtime_instance.t) ->
            String.equal runtime.id "ollama_cloud.minimax-m3")
         runtimes
     with
     | None -> fail "expected MiniMax M3 Ollama Cloud runtime in seed"
     | Some runtime ->
       check string "MiniMax M3 api name" "minimax-m3" runtime.model.api_name;
       check (option (pair int string)) "MiniMax M3 provider-derived context"
         (Some (512000, "capability"))
         (Runtime_instance.resolve_max_context_of_runtime runtime
          |> Option.map (fun (n, source) -> n, Runtime_instance.max_context_source_to_string source));
       (match runtime.model.capabilities with
        | Some caps ->
          check (option bool) "MiniMax M3 image input declared" (Some true)
            caps.supports_image_input;
          check (option bool) "MiniMax M3 multimodal input declared" (Some true)
            caps.supports_multimodal_inputs
        | None -> fail "expected MiniMax M3 capabilities");
       (match
          Llm_provider.Provider_config.capabilities_for_config_model
            (agent_core_provider_config runtime)
        with
        | Some (resolved : Llm_provider.Capabilities.capabilities) ->
          check bool "MiniMax M3 structured output disabled" false
            resolved.supports_structured_output;
          check bool "MiniMax M3 forced tool_choice disabled" false
            resolved.supports_tool_choice;
          (* JSON mode comes from the ollama_cloud catalog row for this
             binding's wire, and config/runtime.toml says nothing about it —
             which is what a config should say when the catalog decides. The
             second check fails the moment an inert line is written back into
             that block, which is the mistake this whole thread came from
             (#37435). *)
          check bool "MiniMax M3 response_format json follows its catalog row"
            true resolved.supports_response_format_json;
          check (option bool) "and the seed declares nothing for it" None
            (Option.bind runtime.model.capabilities (fun (caps :
               Runtime_schema.model_capabilities) ->
               Some caps.supports_response_format_json)
             |> Option.join)
        | None -> fail "expected MiniMax M3 resolved capabilities"))

(* The lane-resolution test below iterates the lanes a config declares, so it
   passes vacuously on a config that declares none of them. Startup does the
   opposite: it requires every id in
   Standalone_lane.required_ids to be present with a
   non-empty slot list and synthesizes nothing. Absence is therefore the failure
   mode no existing test could see — #25671 added hitl_auto_judge and main failed
   every push for ~29 hours because the boot path that would have caught it runs
   only on push-to-main (#25663). This asserts presence, against the same value
   startup reads. *)
let render_runtime_toml_errors (errors : Runtime_toml.parse_error list) =
  errors
  |> List.map (fun (error : Runtime_toml.parse_error) ->
    Printf.sprintf "%s: %s" error.path error.message)
  |> String.concat "; "
;;

let assert_mandatory_exact_output_lanes_declared ~label path =
  check bool (label ^ " exists") true (Sys.file_exists path);
  match Runtime_toml.parse_file path with
  | Error errors -> failf "%s should load: %s" label (render_runtime_toml_errors errors)
  | Ok (config : Runtime_schema.config) ->
    List.iter
      (fun lane_id ->
         match
           List.find_opt
             (fun (lane : Runtime_schema.exact_output_lane_decl) ->
                String.equal (Runtime_schema.exact_lane_key lane.owner) lane_id)
             config.exact_output_lane_decls
         with
         | None ->
           failf
             "%s must declare mandatory exact-output lane %s; startup raises \
              Config_error instead of synthesizing it"
             label
             lane_id
         | Some { slot_ids = []; _ } ->
           failf
             "%s declares mandatory exact-output lane %s with no slots; startup \
              requires at least one AGENT_CORE target ref"
             label
             lane_id
         | Some { slot_ids = _ :: _; _ } -> ())
      Standalone_lane.required_ids
;;

let boot_path_fixtures_root () =
  Filename.concat (repo_root ()) "scripts/fixtures"
;;

let release_evidence_fixture_dir () =
  Filename.concat (boot_path_fixtures_root ()) "release-evidence"
;;

(* Discovered, not enumerated: any scripts/fixtures/<name>/runtime.toml is a
   boot-path config and is checked without touching this test. Enumerating the
   sites by hand is what let four of them be patched in #25700 while the fifth
   drifted. *)
let discover_boot_path_fixture_runtime_tomls () =
  let root = boot_path_fixtures_root () in
  if not (Sys.file_exists root) then []
  else
    Sys.readdir root
    |> Array.to_list
    |> List.sort String.compare
    |> List.filter_map (fun entry ->
      let candidate = Filename.concat (Filename.concat root entry) "runtime.toml" in
      if Sys.file_exists candidate then Some ("scripts/fixtures/" ^ entry ^ "/runtime.toml", candidate)
      else None)
;;

(* The probe and SystemOne dial the Ollama that runtime.toml declares. The
   shipped file names the addresses they dialled before #56516 took the
   copies out of code, so a fresh workspace reaches the same Ollama. *)
let test_repo_runtime_toml_names_the_ollama_addresses () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  let cfg =
    match Runtime_toml.parse_file path with
    | Ok cfg -> Some cfg
    | Error errors -> failf "repo runtime.toml parse failed: %s" (render_runtime_toml_errors errors)
  in
  let no_env _ = None in
  let ollama_host value = function "OLLAMA_HOST" -> Some value | _ -> None in
  check (result string string) "local Ollama is [providers.ollama]"
    (Ok "http://127.0.0.1:11434") (Tool_local_runtime_ollama.local ~getenv:no_env cfg);
  check (result string string) "OLLAMA_HOST names the local Ollama first"
    (Ok "http://10.0.0.5:11434")
    (Tool_local_runtime_ollama.local ~getenv:(ollama_host "10.0.0.5") cfg);
  check (result string string) "Ollama Cloud is [providers.ollama_cloud]"
    (Ok "https://ollama.com/v1") (Tool_local_runtime_ollama.cloud cfg);
  check bool "a malformed OLLAMA_HOST is refused, not replaced" true
    (Result.is_error (Tool_local_runtime_ollama.local ~getenv:(ollama_host ":abc") cfg));
  check bool "an undeclared provider names no address" true
    (Result.is_error (Tool_local_runtime_ollama.declared_endpoint cfg "no_such_provider"));
  check bool "no loaded configuration names no address" true
    (Result.is_error (Tool_local_runtime_ollama.local ~getenv:no_env None))
;;

let test_repo_runtime_toml_vendor_ssot_alignment () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  let cfg =
    match Runtime_toml.parse_file path with
    | Ok cfg -> cfg
    | Error errors -> failf "repo runtime.toml parse failed: %s" (render_runtime_toml_errors errors)
  in
  let runtimes =
    match load_list_text ~config_path:path with
    | Ok (runtimes, _, _, _, _) -> runtimes
    | Error msg -> failf "repo runtime.toml load failed: %s" msg
  in
  (match
     List.find_opt
       (fun (p : Runtime_schema.provider) -> String.equal p.id "ollama")
       cfg.providers
   with
   | None -> fail "missing [providers.ollama] in config/runtime.toml"
   | Some provider ->
     (match provider.transport with
      | Runtime_schema.Http endpoint ->
        check string "Ollama seed uses IPv4 loopback SSOT (never localhost)"
          "http://127.0.0.1:11434" endpoint
      | Runtime_schema.Cli _ -> fail "expected HTTP transport for ollama"));
  List.iter
    (fun runtime_id ->
       match find_runtime runtimes runtime_id with
       | None -> failf "missing Ollama seed runtime %s" runtime_id
       | Some runtime ->
         check (option string) (runtime_id ^ " sets keep-alive = 30m") (Some "30m")
           runtime.binding.keep_alive)
    [ "ollama.gemma4-26b-a4b-qat"; "ollama.gemma4-e2b-it-qat" ];
  (match find_runtime runtimes "glm-coding.glm-5-4" with
   | None -> fail "missing glm-coding.glm-5-4 in seed"
   | Some runtime ->
     match
       Llm_provider.Provider_config.capabilities_for_config_model
         (agent_core_provider_config runtime)
     with
     | Some caps ->
       check (option int) "glm-5-4 resolves catalog max_output_tokens = 131072"
         (Some 131072) caps.max_output_tokens;
       check bool "glm-5-4 reads images" true caps.supports_image_input
     | None -> fail "expected glm-5-4 resolved capabilities");
  List.iter
    (fun (model_id, expected_ctx) ->
       match
         List.find_opt
           (fun (m : Runtime_schema.model_spec) -> String.equal m.id model_id)
           cfg.models
       with
       | None -> failf "missing Codex seed model %s" model_id
       | Some model ->
         check (option int) (model_id ^ " max-context matches models.toml")
           (Some expected_ctx) model.max_context)
    [ "codex-gpt-6-2-sol", 500000
    ; "codex-gpt-6-3-astra-low", 272000
    ; "codex-gpt-6-3-astra-medium", 272000
    ; "codex-gpt-6-3-astra-high", 272000
    ]
;;

let test_repo_runtime_toml_declares_mandatory_exact_output_lanes () =
  assert_mandatory_exact_output_lanes_declared
    ~label:"config/runtime.toml"
    (Filename.concat (repo_root ()) "config/runtime.toml")
;;

let test_boot_path_fixtures_declare_mandatory_exact_output_lanes () =
  let fixtures = discover_boot_path_fixture_runtime_tomls () in
  (* Without this the scan below passes vacuously when discovery finds nothing —
     the same absence-is-invisible shape this whole test exists to reject. *)
  check bool "at least one boot-path fixture was discovered" true (fixtures <> []);
  List.iter
    (fun (label, path) -> assert_mandatory_exact_output_lanes_declared ~label path)
    fixtures
;;

(* #25685: a boot that finds several mandatory lanes unusable reports all of
   them in one Config_error, so the first failed boot names every key to set,
   and the error points at the keys, not at resetting runtime.toml. *)
let mandatory_lane_violation_pair = function
  | Server_runtime_bootstrap.Mandatory_lane_missing { lane_id } -> "missing", lane_id
  | Server_runtime_bootstrap.Mandatory_lane_without_slots { lane_id } ->
    "without_slots", lane_id
;;

let test_boot_reports_every_unusable_mandatory_exact_output_lane_at_once () =
  let lane_ids = Standalone_lane.required_ids in
  let violations lanes =
    Server_runtime_bootstrap.For_testing.mandatory_exact_output_lane_violations lanes
    |> List.map mandatory_lane_violation_pair
  in
  let lane_decl ?(slot_ids = []) id =
    { Runtime_schema.owner = Option.get (Runtime_schema.exact_lane_owner_of_key id)
    ; enabled = true; slot_ids; max_output_tokens = None; thinking = None }
  in
  match lane_ids with
  | [] | [ _ ] -> fail "this case needs at least two mandatory lanes"
  | first :: rest ->
    check
      (list (pair string string))
      "no declarations: every mandatory lane is missing"
      (List.map (fun lane_id -> "missing", lane_id) lane_ids)
      (violations []);
    let declared = [ lane_decl first ] in
    check
      (list (pair string string))
      "one empty, the rest undeclared: all reported"
      (("without_slots", first) :: List.map (fun lane_id -> "missing", lane_id) rest)
      (violations declared);
    check
      (list (pair string string))
      "every lane with a slot of either kind: nothing reported"
      []
      (violations
         (lane_decl ~slot_ids:[ "cli.runtime" ] first
          :: List.map (fun lane_id -> lane_decl ~slot_ids:[ "provider.model" ] lane_id) rest));
    (match
       Server_runtime_bootstrap.For_testing.require_explicit_mandatory_exact_output_lanes
         ~config_path:"runtime.toml"
         declared
     with
     | () -> fail "unusable mandatory lanes must raise Config_error"
     | exception Env_config_core.Config_error message ->
       List.iter
         (fun lane_id ->
            check bool
              (Printf.sprintf "the one error names the key for %s" lane_id)
              true
              (String_util.contains_substring
                 message
                 ("runtime.exact_output_lanes." ^ lane_id)))
         lane_ids;
       check bool "the error does not advise reseeding" false
         (String_util.contains_substring message "reseed"))
;;

(* Every shipped config -- the seed and each boot-path fixture -- is read by a
   real boot, so an exact slot on an HTTP provider without
   [exact-body-timeout-s] would refuse the whole file there (#38779). Read at
   parse level on purpose: a full load of the seed needs a deployment catalog
   and credentials this test does not own, and would hide this finding behind
   whichever unrelated check fails first. *)
let exact_slots_missing_body_deadline (config : Runtime_schema.config) =
  let provider_of_slot slot_id =
    match
      List.find_opt
        (fun binding -> String.equal (Runtime_instance.id_of_binding binding) slot_id)
        config.bindings
    with
    | None -> None
    | Some (binding : Runtime_schema.binding) ->
      List.find_opt
        (fun (provider : Runtime_schema.provider) ->
           String.equal provider.id binding.provider_id)
        config.providers
  in
  List.concat_map
    (fun (lane : Runtime_schema.exact_output_lane_decl) ->
       List.filter_map
         (fun slot_id ->
            match provider_of_slot slot_id with
            | None -> None
            | Some { Runtime_schema.transport = Runtime_schema.Cli _; _ } -> None
            | Some { Runtime_schema.transport = Runtime_schema.Http _; exact_body_timeout_s = Some _; _ } ->
              None
            | Some { Runtime_schema.transport = Runtime_schema.Http _; exact_body_timeout_s = None; id; _ } ->
              Some (Printf.sprintf "%s slot %s (provider %s)" (Runtime_schema.exact_lane_key lane.owner) slot_id id))
         lane.slot_ids)
    config.exact_output_lane_decls
;;

let test_shipped_configs_declare_exact_slot_body_deadlines () =
  let shipped =
    ("config/runtime.toml", Filename.concat (repo_root ()) "config/runtime.toml")
    :: discover_boot_path_fixture_runtime_tomls ()
  in
  List.iter
    (fun (label, path) ->
       match Runtime_toml.parse_file path with
       | Error errors -> failf "%s should parse: %s" label (render_runtime_toml_errors errors)
       | Ok config ->
         check (list string)
           (label ^ " exact slots whose HTTP provider declares no exact-body-timeout-s")
           []
           (exact_slots_missing_body_deadline config))
    shipped
;;

(* release-evidence.sh boots the installed binary with no environment secret,
   so the second startup gate (require_usable_mandatory_exact_output_lanes,
   which calls resolve_lane) only passes if the fixture's lane slots are
   admitted and resolved from the fixture's synthetic inline credential. The
   assertions below require the provider to own that inline credential. *)
let test_release_evidence_fixture_lanes_resolve_without_environment_credentials () =
  let fixture_dir = release_evidence_fixture_dir () in

  let fixture_runtime_path = Filename.concat fixture_dir "runtime.toml" in
  match Runtime_toml.parse_file fixture_runtime_path with
  | Error errors ->
    failf
      "release-evidence smoke runtime.toml should load: %s"
      (render_runtime_toml_errors errors)
  | Ok (config : Runtime_schema.config) ->
    let provider =
      match
        List.find_opt
          (fun (provider : Runtime_schema.provider) ->
             String.equal provider.id "ollama_cloud")
          config.providers
      with
      | Some provider -> provider
      | None -> fail "release-evidence smoke must declare its loopback provider"
    in
    (match provider.transport with
     | Runtime_schema.Http endpoint ->
       check string "release-evidence provider stays isolated" "http://127.0.0.1:9/v1" endpoint
     | Runtime_schema.Cli _ -> fail "release-evidence provider must use the loopback HTTP fixture");
    (match provider.credentials with
     | Some (Runtime_schema.Inline "release-evidence-loopback") -> ()
     | _ -> fail "release-evidence provider must own its synthetic inline credential");
    let snapshot = snapshot_of_config ~label:"release-evidence smoke" fixture_runtime_path in
    let default_runtime_id =
      match config.default_runtime_id with
      | Some runtime_id -> runtime_id
      | None -> fail "release-evidence smoke runtime.toml must declare a default runtime"
    in
    let binding =
      match
        List.find_opt
          (fun (binding : Runtime_schema.binding) ->
             String.equal
               (Runtime_schema.binding_key binding)
               default_runtime_id)
          config.bindings
      with
      | Some binding -> binding
      | None ->
        failf
          "release-evidence smoke default runtime %s must resolve to a binding"
          default_runtime_id
    in
    let runtime =
      match Runtime_instance.of_binding config binding with
      | Ok runtime -> runtime
      | Error reason ->
        failf
          "release-evidence smoke default runtime must materialize: %s"
          (Runtime_config_error.string_of_drop_reason reason)
    in
    let provider_config = agent_core_provider_config runtime in
    check bool "synthetic credential reaches dispatch" false
      (Llm_provider.Secret.is_empty provider_config.api_key);
    (match Runtime_instance.validate_dispatch_credential ~provider_config runtime with
     | Ok () -> ()
     | Error error ->
       failf
         "release-evidence smoke dispatch credential must be usable: %s"
         (Runtime_instance.dispatch_credential_error_to_string error));
    List.iter
      (fun lane_id ->
         match
           List.find_opt
             (fun (lane : Runtime_schema.exact_output_lane_decl) ->
                String.equal (Runtime_schema.exact_lane_key lane.owner) lane_id)
             config.exact_output_lane_decls
         with
         | None ->
           failf
             "release-evidence smoke runtime.toml must declare lane %s"
             lane_id
         | Some lane ->
           check bool
             (Printf.sprintf "lane %s has slots" lane_id)
             true
             (lane.slot_ids <> []);
           List.iter
             (fun target_ref ->
                match Exact_output.admit_target_ref snapshot target_ref with
                | Error _ ->
                  failf
                    "release-evidence smoke lane %s target %s must exist in the \
                     frozen catalog"
                    lane_id
                    target_ref
                | Ok admitted_target ->
                  (match Exact_output.resolve_target admitted_target with
                   | Ok _ -> ()
                   | Error _ ->
                     failf
                       "release-evidence smoke lane %s target %s must resolve \
                        with no credential in the environment"
                       lane_id
                       target_ref))
             lane.slot_ids)
      Standalone_lane.required_ids
;;

(* One-off, on the ci branch only: the harness settings ask for what they asked before. *)
let harness_settings ~label path =
  match load_list_text ~config_path:path with
  | Error msg -> failf "%s: %s" label msg
  | Ok (runtimes, default, _assignments, _media_failover, _lanes) ->
    let config =
      match Runtime_toml.parse_file path with
      | Ok config -> config
      | Error errors -> failf "%s: %s" label (render_runtime_toml_errors errors)
    in
    let slots =
      List.concat_map
        (fun (lane : Runtime_schema.exact_output_lane_decl) -> lane.slot_ids)
        config.exact_output_lane_decls
    in
    let snapshot = snapshot_of_config ~label path in
    let answer slot =
      match Exact_output.admit_target_ref snapshot slot with
      | Error _ -> "not admitted"
      | Ok target ->
        (match Exact_output.resolve_target target with
         | Ok _ -> "resolves"
         | Error _ -> "admitted, does not resolve")
    in
    let default_window =
      match Runtime_instance.resolve_max_context_of_runtime default with
      | Some (tokens, _) -> tokens
      | None -> 0
    in
    (List.length runtimes, default_window), List.map answer slots
;;

let test_the_harness_settings_ask_for_what_they_asked_before () =
  let path name = Filename.concat (boot_path_fixtures_root ()) (name ^ "/runtime.toml") in
  let outcome = pair (pair int int) (list string) in
  List.iter
    (fun (now, before) ->
       check outcome now
         (harness_settings ~label:before (path before))
         (harness_settings ~label:now (path now)))
    [ "transport-harness", "was-transport-harness"; "now-item-http", "was-item-http" ];
  check outcome "the Item settings resolve without a key of the host"
    ((1, 32768), [ "resolves"; "resolves"; "resolves" ])
    (harness_settings ~label:"item-http" (path "now-item-http"))
;;

let test_deployment_exact_output_catalog_admits_seed_lanes () =
  let root = repo_root () in
  let runtime_path = Filename.concat root "config/runtime.toml" in
  (* Seed credentials are resolved during the runtime load and carried by the
     resulting exact target bindings. *)

  let every_seed_key =
    [ "ZAI_API_KEY", Some "exact-output-seed-test"
    ; "KIMI_API_KEY", Some "exact-output-seed-test"
    ; "OLLAMA_CLOUD_API_KEY", Some "exact-output-seed-test"
    ]
  in
  (* [OLLAMA_API_KEY] is the fallback name the runtime also reads for the
     Ollama Cloud binding; a first install has neither. *)
  let public_key_only =
    [ "ZAI_API_KEY", Some "first-install-glm-key"
    ; "KIMI_API_KEY", None
    ; "OLLAMA_CLOUD_API_KEY", None
    ; "OLLAMA_API_KEY", None
    ]
  in
  let output_requirement =
    Exact_output.make_output_requirement
      ~schema:
        (`Assoc
           [ "type", `String "object"
           ; "properties", `Assoc []
           ; "additionalProperties", `Bool false
           ])
      ~minimum_guarantee:Exact_output.Json_syntax
  in
  let messages =
    [ Llm_provider.Types.text_message
        Llm_provider.Types.User
        "Return one JSON object."
    ]
  in
  match Runtime_toml.parse_file runtime_path with
  | Error _ -> fail "repo runtime.toml exact-output lanes must parse"
  | Ok config ->
    let snapshot =
      snapshot_of_config ~environment:every_seed_key ~label:"deployment seed" runtime_path
    in
    (* Every GLM binding the seed declares has to come up on the public key
       alone; a first install has no coding-plan key. *)
    let single_key_snapshot =
      snapshot_of_config ~environment:public_key_only ~label:"single-key GLM" runtime_path
    in
    List.iter
      (fun (binding : Runtime_schema.binding) ->
         if String.equal binding.provider_id "glm-coding"
         then (
           let id = Runtime_schema.binding_key binding in
           match Exact_output.admit_target_ref single_key_snapshot id with
           | Error _ -> failf "GLM target %s must admit with the public key" id
           | Ok admitted ->
             (match Exact_output.resolve_target admitted with
              | Ok _ -> ()
              | Error _ -> failf "GLM target %s must require only ZAI_API_KEY" id)))
      config.bindings;
    List.iter
      (fun (lane : Runtime_schema.exact_output_lane_decl) ->
         List.iter
           (fun target_ref ->
              match Exact_output.admit_target_ref snapshot target_ref with
              | Ok admitted_target ->
                (match Exact_output.resolve_target admitted_target with
                 | Error _ ->
                   failf
                     "exact-output lane %s target %s must resolve with fixture credentials"
                     (Runtime_schema.exact_lane_key lane.owner)
                     target_ref
                 | Ok target ->
                   (match
                      Exact_output.admit
                        ~target
                        ~messages
                        output_requirement
                    with
                    | Ok _ -> ()
                    | Error _ ->
                      failf
                        "exact-output lane %s target %s must satisfy Json_syntax"
                        (Runtime_schema.exact_lane_key lane.owner)
                        target_ref))
              | Error _ ->
                failf
                  "exact-output lane %s target %s must exist in the frozen catalog"
                  (Runtime_schema.exact_lane_key lane.owner)
                  target_ref)
           lane.slot_ids)
      config.exact_output_lane_decls

let test_toml_catalog_resolves_web_search_keys () =
  let doc =
    parse_or_fail
      "[web_search]\n\
       searxng_url = \"http://localhost:8888\"\n\
       provider = \"auto\"\n\
       provider_order = \"searxng,brave,tavily\"\n\
       fallbacks = \"tavily,exa\"\n\
       timeout_sec = 12\n\
       cache_ttl_sec = 45.5\n"
  in
  let count, overrides =
    Keeper_runtime_config.resolve_overrides ~env_lookup:empty_env doc
  in
  check int "applied web search overrides" 6 count;
  check (option string) "searxng url" (Some "http://localhost:8888")
    (List.assoc_opt "MASC_WEB_SEARCH_SEARXNG_URL" overrides);
  check (option string) "provider" (Some "auto")
    (List.assoc_opt "MASC_WEB_SEARCH_PROVIDER" overrides);
  check (option string) "provider order" (Some "searxng,brave,tavily")
    (List.assoc_opt "MASC_WEB_SEARCH_PROVIDER_ORDER" overrides);
  check (option string) "fallbacks" (Some "tavily,exa")
    (List.assoc_opt "MASC_WEB_SEARCH_FALLBACKS" overrides);
  check (option string) "timeout" (Some "12")
    (List.assoc_opt "MASC_WEB_SEARCH_TIMEOUT_SEC" overrides);
  check (option string) "cache ttl" (Some "45.5")
    (List.assoc_opt "MASC_WEB_SEARCH_CACHE_TTL_SEC" overrides);
  (* No [web_search] key reads the environment: a shell that exports the
     store name, or the variable SearXNG's address once came from, changes
     nothing. *)
  let exported name =
    if List.mem name [ "MASC_WEB_SEARCH_SEARXNG_URL"; "MASC_SEARXNG_URL" ]
    then Some "http://operator.example"
    else None
  in
  let count, overrides =
    Keeper_runtime_config.resolve_overrides ~env_lookup:exported doc
  in
  check int "the environment preempts no web search key" 6 count;
  check (option string) "searxng url still comes from the file"
    (Some "http://localhost:8888")
    (List.assoc_opt "MASC_WEB_SEARCH_SEARXNG_URL" overrides)

let test_runtime_toml_reserves_web_search_namespace () =
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [web_search]\n\
     searxng_url = \"http://localhost:8888\"\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    failf "runtime TOML should parse with [web_search]:\n%s" rendered
  | Ok cfg ->
    check int "web_search is not a provider binding" 1
      (List.length cfg.Runtime_schema.bindings);
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option int) "missing max-concurrent means no static cap" None
         binding.Runtime_schema.max_concurrent
     | _ -> ());
    check (option string) "default route" (Some "main")
      cfg.Runtime_schema.default_runtime_id

let test_runtime_toml_rejects_unknown_runtime_key () =
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     defualt = \"local.typo\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Ok _ -> failf "unknown [runtime] key should fail parse"
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    check bool "error mentions runtime.defualt" true
      (String_util.contains_substring rendered "runtime.defualt");
    check bool "error explains unknown runtime key" true
      (String_util.contains_substring rendered "unknown [runtime] key")

let test_runtime_toml_allows_runtime_profile_tables () =
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.primary_profile]\n\
     members = [\"local.sample\"]\n\
     tiers = [\"primary_profile\"]\n\
     \n\
     [runtime.secondary_profile]\n\
     members = [\"local.sample\"]\n\
     tiers = [\"secondary_profile\"]\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    failf "runtime TOML should allow [runtime.<profile>] tables:\n%s" rendered
  | Ok cfg ->
    check (option string) "default route" (Some "main")
      cfg.Runtime_schema.default_runtime_id;
    check int "profile tables are not provider bindings" 1
      (List.length cfg.Runtime_schema.bindings)

let test_runtime_toml_rejects_removed_media_failover () =
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     media_failover = [\"local.sample\"]\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Ok _ -> failf "removed [runtime].media_failover should fail parse"
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    check bool "error mentions runtime.media_failover" true
      (String_util.contains_substring rendered "runtime.media_failover");
    check bool "error explains hard cut and replacement" true
      (String_util.contains_substring rendered "media_failover was removed")

let test_runtime_toml_parses_optional_media_table () =
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.media]\n\
     vision_reader = \"local.sample\"\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    failf "runtime TOML should parse [runtime.media]:\n%s" rendered
  | Ok cfg ->
    check (option string) "vision_reader" (Some "local.sample")
      cfg.Runtime_schema.media.vision_reader;
    check (option string) "image_generator" None
      cfg.Runtime_schema.media.image_generator

(** The runtime singletons were migrated from plain [ref]s to [Atomic.t] so
    that reads from worker domains on OCaml 5 see published writes.  This test
    exercises the public getter surface after [init_default] to ensure the
    atomic reads return consistent, repeatable values. *)
let test_runtime_atomic_getters_are_consistent_after_init () =
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  match Runtime.init_default ~config_path:path with
  | Error msg -> failf "repo runtime.toml should init: %s" msg
  | Ok () ->
    let default1 = Runtime.get_default_runtime () in
    let default2 = Runtime.get_default_runtime () in
    check
      (option string)
      "get_default_runtime is stable"
      (Option.map (fun (rt : Runtime_instance.t) -> rt.id) default1)
      (Option.map (fun (rt : Runtime_instance.t) -> rt.id) default2);
    let ids1 = Runtime.get_runtime_ids () in
    let ids2 = Runtime.get_runtime_ids () in
    check (list string) "get_runtime_ids is stable" ids1 ids2;
    check bool "default runtime resolves through atomic cache"
      true
      (match Runtime.get_default_runtime () with
       | Some rt -> Option.is_some (Runtime.get_runtime_by_id rt.id)
       | None -> false)

let test_runtime_toml_parses_optional_max_concurrent () =
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     max-concurrent = 7\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    failf "runtime TOML should parse optional max-concurrent:\n%s" rendered
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option int) "explicit max-concurrent opt-in" (Some 7)
         binding.Runtime_schema.max_concurrent
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

(* return-progress is a step's opt-in (like keep-alive /
   num-ctx) that asks an OpenAI-compat server to stream prompt_progress chunks
   during prefill. Omitted must stay None — only an explicit declaration may
   put the field on the wire. *)
let test_runtime_toml_parses_optional_return_progress () =
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\", return-progress = true }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    failf "runtime TOML should parse optional return-progress:\n%s" rendered
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option bool) "explicit return-progress opt-in" (Some true)
         binding.Runtime_schema.return_progress
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

(* An R1-style reasoning model can restate the same thought until the turn
   dies, and Ollama's own control for that is repeat_penalty over
   repeat_last_n tokens. Neither could be declared at all, so the remedy was
   unreachable from configuration. A step states them, as it does keep-alive
   and num-ctx: both are Ollama options rather than a portable sampling knob. *)
let test_runtime_toml_parses_repetition_samplers () =
  let content =
    "[providers.local]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\", repeat-penalty = 1.15, repeat-last-n = 1024 }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    failf "runtime TOML should parse the repetition samplers:\n%s" rendered
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option int) "explicit repeat-last-n" (Some 1024)
         binding.Runtime_schema.repeat_last_n;
       (match binding.Runtime_schema.repeat_penalty with
        | Some value -> check bool "explicit repeat-penalty" true (Float.equal value 1.15)
        | None -> failf "repeat-penalty should be declared")
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

let test_runtime_toml_omitted_repetition_samplers_stay_none () =
  let content = "[providers.local]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n" in
  match Runtime_toml.parse_string content with
  | Error _ -> failf "runtime TOML without the samplers should still parse"
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option int) "omitted repeat-last-n stays None" None
         binding.Runtime_schema.repeat_last_n;
       check bool "omitted repeat-penalty stays None" true
         (Option.is_none binding.Runtime_schema.repeat_penalty)
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

(* 0 and below would silence the sampler while reading as "configured", so the
   declaration is rejected instead of being carried onto the wire. *)
let test_runtime_toml_rejects_non_positive_repeat_penalty () =
  let content = "[providers.local]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\", repeat-penalty = 0.0 }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n" in
  match Runtime_toml.parse_string content with
  | Ok _ -> failf "repeat-penalty = 0.0 should be rejected"
  | Error errs ->
    check bool "names the offending key" true
      (List.exists
         (fun (err : Runtime_toml.parse_error) ->
           String.equal err.path "runtime.orders.main.steps.1.repeat-penalty")
         errs)

(* Interactive chat turns reserve [Priority] via [admission_class_of_caller];
   standalone verdict lanes run as [Standard] and memory/curation lanes run as
   [Background]. Read from the one function the lanes' call sites use. *)
let test_standalone_lanes_admission_classes () =
  check
    (list (pair string string))
    "admission class per lane"
    [ "librarian_exact", "background"
    ; "hitl_auto_judge", "standard"
    ; "board_attention_exact", "standard"
    ; "verifier_exact", "standard"
    ; "candle_appraiser", "standard"
    ; "librarian_memory", "background"
    ; "workspace_memory_curator", "background"
    ]
    (List.map
       (fun lane ->
          ( Standalone_lane.to_id lane
          , Llm_provider.Admission_class.to_string (Standalone_lane.admission_class lane) ))
       Standalone_lane.all);
  check
    string
    "interactive chat reserves priority admission"
    "priority"
    (Llm_provider.Admission_class.to_string
       (Standalone_lane.admission_class_of_caller Standalone_lane.Interactive_chat));
  List.iter
    (fun lane ->
       check
         string
         (Standalone_lane.to_id lane ^ " caller class matches standalone class")
         (Llm_provider.Admission_class.to_string (Standalone_lane.admission_class lane))
         (Llm_provider.Admission_class.to_string
            (Standalone_lane.admission_class_of_caller (Standalone_lane.Standalone lane))))
    Standalone_lane.all

(* The seed declares the run limit on glm-coding; every runtime built from a
   glm-coding binding carries it with that binding's permit count, and its
   ordinary requests stay [Standard]. Interactive chat turns reserve [Priority];
   standalone verdict lanes run as [Standard]. *)
let test_repo_glm_coding_runtimes_carry_the_priority_run_limit () =
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  match load_list_text ~config_path:path with
  | Error msg -> failf "repo runtime.toml should load: %s" msg
  | Ok (runtimes, _default, _assignments, _media_failover, _lanes) ->
    let glm_configs =
      List.filter_map
        (fun (runtime : Runtime_instance.t) ->
           match runtime.execution with
           | Runtime_execution.Agent_core sealed
             when (Runtime_account_access.api_declaration sealed).Llm_provider.Provider_config.provider_id
                  = Some "glm-coding" ->
             Some (runtime.id, Masc_test_deps.api_config sealed)
           | Runtime_execution.Agent_core _
           | Runtime_execution.Codex_app_server _
           | Runtime_execution.Claude_code _
           | Runtime_execution.Acp _ -> None)
        runtimes
    in
    check bool "the seed has glm-coding runtimes" true (glm_configs <> []);
    List.iter
      (fun (id, (config : Llm_provider.Provider_config.t)) ->
         check (option int) (id ^ " run limit") (Some 3) config.admission_priority_run_limit;
         check (option int) (id ^ " permit count") (Some 4) config.max_concurrent_requests;
         check string (id ^ " class") "standard"
           (Llm_provider.Admission_class.to_string config.admission_class))
      glm_configs

(* -1 is Ollama's "the whole context"; anything below it has no meaning. *)
let test_runtime_toml_rejects_repeat_last_n_below_minus_one () =
  let content = "[providers.local]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\", repeat-last-n = -2 }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n" in
  match Runtime_toml.parse_string content with
  | Ok _ -> failf "repeat-last-n = -2 should be rejected"
  | Error errs ->
    check bool "names the offending key" true
      (List.exists
         (fun (err : Runtime_toml.parse_error) ->
           String.equal err.path "runtime.orders.main.steps.1.repeat-last-n")
         errs)

(* The samplers above are Ollama /api/chat [options] fields. Declared against a
   provider that speaks anything else there is no request field to carry them,
   and before this Gate the value was accepted, dropped, and never reported --
   so a deployment could "configure" the repetition remedy on an
   OpenAI-compatible lane and watch the loop continue. Probed 2026-08-25 against
   ollama.com/v1 with deepseek-v4-flash:0731 at seed 7: repeat_penalty=1.15
   returned 65 completion tokens against a 63-token baseline, i.e. ignored. *)
let test_runtime_toml_rejects_repetition_samplers_off_the_ollama_wire () =
  let content =
    "[providers.cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://example.invalid/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"cloud\", model = \"sample\", repeat-penalty = 1.15, repeat-last-n = 1024 }]\n\
     \n\
     [runtime.services.cloud.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Ok _ ->
    failf "repetition samplers on an OpenAI-compatible provider should be rejected"
  | Error errs ->
    let named path =
      List.exists
        (fun (err : Runtime_toml.parse_error) -> String.equal err.path path)
        errs
    in
    check bool "names repeat-penalty" true
      (named "runtime.orders.main.steps.1.repeat-penalty");
    check bool "names repeat-last-n" true
      (named "runtime.orders.main.steps.1.repeat-last-n")

(* The same declaration on the wire that does carry it must keep parsing, so the
   Gate above is about the wire and not about the keys. *)
let test_runtime_toml_keeps_repetition_samplers_on_the_ollama_wire () =
  let content =
    "[providers.local]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\", repeat-penalty = 1.15 }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Error _ -> failf "ollama-http must still accept the samplers"
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check bool "sampler survives" true
         (Option.is_some binding.Runtime_schema.repeat_penalty)
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

(* Measured 2026-08-25 over 1516 turns on ollama_cloud deepseek-v4-flash:0731:
   output_tokens <= 2048 on 1392 turns, 2048..8192 on 38, then exactly 65536 on
   86 -- the provider's own cap, reached only by generations that had collapsed
   into single-token repetition. Nothing at all landed in 8192..65535. Without a
   declared budget AGENT_CORE omits the wire field and every collapse runs to that
   cap, so a step has to be able to declare the value. *)
let test_runtime_toml_parses_max_tokens () =
  let content =
    "[providers.cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://example.invalid/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"cloud\", model = \"sample\", max-tokens = 16384 }]\n\
     \n\
     [runtime.services.cloud.models.sample]\n\
     max-context = 1048576\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    failf
      "max-tokens should parse: %s"
      (String.concat
         "; "
         (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option int) "declared max-tokens" (Some 16384)
         binding.Runtime_schema.max_tokens;
       (* The declaration is worthless unless it survives into the config the
          request builder reads, which is the step that was missing entirely. *)
       (match provider_config_for_binding cfg binding with
        | Error reason -> failf "provider_config should build: %s" reason
        | Ok provider_config ->
          check (option int) "reaches Provider_config" (Some 16384)
            provider_config.Llm_provider.Provider_config.max_tokens)
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

let test_runtime_toml_omitted_max_tokens_stays_none () =
  let content =
    "[providers.cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://example.invalid/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"cloud\", model = \"sample\" }]\n\
     \n\
     [runtime.services.cloud.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Error _ -> failf "a step without max-tokens must still parse"
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option int) "omitted max-tokens stays None" None
         binding.Runtime_schema.max_tokens
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

(* 0 reads as "configured" while asking for no output at all. Reject it here
   rather than letting each envelope fail differently at dispatch. *)
let test_runtime_toml_rejects_non_positive_max_tokens () =
  let content =
    "[providers.cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://example.invalid/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"cloud\", model = \"sample\", max-tokens = 0 }]\n\
     \n\
     [runtime.services.cloud.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Ok _ -> failf "max-tokens = 0 should be rejected"
  | Error errs ->
    check bool "names the offending key" true
      (List.exists
         (fun (err : Runtime_toml.parse_error) ->
           String.equal err.path "runtime.orders.main.steps.1.max-tokens")
         errs)

(* [edit_config_text] exists so a caller does not have to load runtime.toml
   itself: loading outside the lock and then committing loses any write that
   landed in between, and the server and the TUI edit different tables of this
   one file. What that buys is only real if the edit is handed the file's
   current text, which is what the first check reads.

   The fixture is the repo's own runtime.toml rather than a hand-written
   minimal one, because the second thing this has to answer is whether the
   [\[tui\]] table the TUI writes there makes the config invalid. The schema
   models no such table; a hand-made fixture would not prove that the file the
   write actually lands on still loads. *)
let test_edit_config_text_reads_the_file_and_commits_the_edit () =
  let source =
    Fs_compat.load_file (Filename.concat (repo_root ()) "config/runtime.toml")
  in
  let snapshot = Runtime.For_testing.snapshot () in
  let path = Filename.temp_file "edit_config_text_" ".toml" in
  let oc = open_out path in
  output_string oc source;
  close_out oc;
  let handed = ref None in
  Fun.protect
    ~finally:(fun () ->
      Runtime.For_testing.restore snapshot;
      try Sys.remove path with
      | Sys_error _ -> ())
    (fun () ->
       match
         Runtime.edit_config_text ~runtime_config_path:path (fun content ->
           handed := Some content;
           content ^ "\n[tui]\ntheme = \"gruvbox-dark\"\n")
       with
       | Error detail ->
         failf "a [tui] table must not make runtime.toml invalid: %s" detail
       | Ok _receipt ->
         check bool "the edit was handed the file's own text" true
           (match !handed with
            | Some seen -> String.equal seen source
            | None -> false);
         check bool "the committed file carries the edit" true
           (String_util.contains_substring
              (Fs_compat.load_file path)
              "theme = \"gruvbox-dark\""))
;;

let with_model_catalog_content content f =
  let path = Filename.temp_file "agent_core-provider-qualified-models" ".toml" in
  let oc = open_out path in
  output_string oc content;
  close_out oc;
  Fun.protect
    ~finally:(fun () ->
       (Llm_provider.Catalog_snapshot.reset ());
       (try Sys.remove path with
        | _ -> ())
       )
    (fun () ->
       match Llm_provider.Model_catalog.load_file path with
       | Error msg -> failf "provider-qualified AGENT_CORE model catalog should load: %s" msg
       | Ok catalog ->
         (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)) ~providers:(None)));
         f ())

(* Config edits now publish the same catalog-validated state as bootstrap.
   These cap/official-client cases declare their synthetic HTTP models too. *)
let with_config_save_model_catalog f =
  let row id = Printf.sprintf
    "[[models]]\nmodel_id = %S\nprovider_name = \"local\"\nbase = \"openai_chat\"\nmax_context_tokens = 1024\n" id in
  with_model_catalog_content (String.concat "\n" (List.map row ["sample"; "lane"; "dormant"])) f

(* An official-client runtime loads with only its window declared. *)
let test_runtime_config_validation_admits_official_client_runtime () =
  with_config_save_model_catalog @@ fun () ->
  let content =
    "[providers.local]\n\
       protocol = \"openai-compatible-http\"\n\
       endpoint = \"http://127.0.0.1:1/v1\"\n\
       \n\
       [providers.subscription]\n\
       protocol = \"claude-code\"\n\
       command = \"/usr/bin/true\"\n\
       \n\
       [runtime]\n\
       default = \"main\"\n\
       \n\
       [runtime.assignments]\n\
       \"probe\" = \"seeded\"\n\
       \n\
       [runtime.orders.main]\n\
       steps = [{ service = \"local\", model = \"sample\" }]\n\
       \n\
       [runtime.orders.seeded]\n\
       steps = [{ service = \"claude-code\", model = \"seeded\" }]\n\
       \n\
       [runtime.services.local.models.sample]\n\
       max-context = 1024\n\
       tools-support = false\n\
       \n\
       [runtime.services.claude-code.models.seeded]\n\
       max-context = 200000\n"
  in
  let attempt text =
    let snapshot = Runtime.For_testing.snapshot () in
    let path = Filename.temp_file "official_seed_" ".toml" in
    let oc = open_out path in
    output_string oc text;
    close_out oc;
    Fun.protect
      ~finally:(fun () ->
        Runtime.For_testing.restore snapshot;
        try Sys.remove path with
        | Sys_error _ -> ())
      (fun () -> Runtime.save_config_text ~runtime_config_path:path text)
  in
  match attempt content with
  | Ok _receipt -> ()
  | Error detail ->
    failf "an official-client Keeper runtime with only a window must load: %s" detail
;;

(* Two models of one account, so both share one admission identity. *)
let two_model_allowance_content ?(provider = "") ~endpoint ~max_concurrent () =
  Printf.sprintf
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = %S\n\
     max-concurrent = %d\n%s\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.orders.lane]\n\
     steps = [{ service = \"local\", model = \"lane\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.services.local.models.lane]\n\
     max-context = 1024\n\
     tools-support = false\n"
    endpoint
    max_concurrent
    provider
;;

let published_provider_config id =
  match
    List.find_opt
      (fun (runtime : Runtime_instance.t) -> String.equal runtime.id id)
      (Runtime.get_runtimes ())
  with
  | None -> failf "%s should be published" id
  | Some runtime -> agent_core_provider_config runtime
;;

let admitted_permits config =
  match Llm_provider.Provider_admission.snapshot_for ~config with
  | Some snapshot -> snapshot.max_slots
  | None -> fail "the account should have an admission scheduler"
;;

(* Saves [first] to a temporary runtime.toml and admits one request on
   local.sample, so the running process holds a scheduler for the account.
   [f] gets the file and the config that request was admitted with. *)
let with_admitted_account ~first f =
  with_config_save_model_catalog @@ fun () ->
  let snapshot = Runtime.For_testing.snapshot () in
  let path = Filename.temp_file "admitted_allowance_" ".toml" in
  Fun.protect
    ~finally:(fun () ->
      Runtime.For_testing.restore snapshot;
      try Sys.remove path with
      | Sys_error _ -> ())
    (fun () ->
       (match Runtime.save_config_text ~runtime_config_path:path first with
        | Ok _receipt -> ()
        | Error detail -> failf "the first save should apply: %s" detail);
       let admitted = published_provider_config "local.sample" in
       Eio_main.run (fun _env ->
         Llm_provider.Provider_admission.with_admission ~config:admitted (fun () -> ()));
       f ~path ~admitted)
;;

(* A save that changes an admitted account's allowance applies to the
   running scheduler, and a request built from the earlier config runs
   under the new allowance. *)
let test_a_save_changes_an_admitted_allowance_live () =
  let content =
    two_model_allowance_content ~endpoint:"http://127.0.0.1:1/live-allowance/v1"
  in
  with_admitted_account ~first:(content ~max_concurrent:2 ())
  @@ fun ~path ~admitted ->
  (match
     Runtime.save_config_text
       ~runtime_config_path:path
       (content ~provider:"admission-priority-run-limit = 3\n" ~max_concurrent:3 ())
   with
   | Ok _receipt -> ()
   | Error detail -> failf "a save that changes the allowance should apply: %s" detail);
  let saved = published_provider_config "local.sample" in
  check (option int) "the new runtime declares the new limit" (Some 3)
    saved.admission_priority_run_limit;
  check int "the running scheduler takes the new permit count" 3 (admitted_permits saved);
  check
    int
    "a request from the earlier config is admitted"
    1
    (Eio_main.run (fun _env ->
       Llm_provider.Provider_admission.with_admission ~config:admitted (fun () -> 1)))
;;

(* [masc runtime-resume] republishes the file on disk; a hand edit of an
   admitted account's allowance applies there too. *)
let test_a_resume_changes_an_admitted_allowance_live () =
  let content =
    two_model_allowance_content ~endpoint:"http://127.0.0.1:1/resumed-allowance/v1"
  in
  with_admitted_account ~first:(content ~max_concurrent:2 ())
  @@ fun ~path ~admitted ->
  let oc = open_out path in
  output_string oc (content ~max_concurrent:4 ());
  close_out oc;
  (match Runtime.init_default_degraded_report ~config_path:path with
   | Ok _ -> ()
   | Error error ->
     failf "the resume should apply: %s" (Runtime.strict_init_error_to_string error));
  check int "the running scheduler takes the new permit count" 4 (admitted_permits admitted)
;;

(* Two provider tables that name one endpoint and one key are one account, and
   its runtimes must declare one allowance; a file that gives them different
   values is refused at save and at load, and names each runtime with what it
   declares. *)
let test_runtimes_on_one_account_that_disagree_are_refused () =
  with_config_save_model_catalog @@ fun () ->
  let provider name max_concurrent =
    Printf.sprintf
      "[providers.%s]\n\
       protocol = \"openai-compatible-http\"\n\
       endpoint = \"http://127.0.0.1:1/disagreeing-allowance/v1\"\n\
       max-concurrent = %d\n\
       \n\
       [runtime.services.%s.models.sample]\n\
       max-context = 1024\n\
       tools-support = false\n\
       \n"
      name
      max_concurrent
      name
  in
  let content =
    provider "local" 2
    ^ provider "mirror" 3
    ^ "[runtime]\n\
       default = \"main\"\n\
       \n\
       [runtime.orders.main]\n\
       steps = [{ service = \"local\", model = \"sample\" }, { service = \"mirror\", model = \"sample\" }]\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  let path = Filename.temp_file "disagreeing_allowance_" ".toml" in
  Fun.protect
    ~finally:(fun () ->
      Runtime.For_testing.restore snapshot;
      try Sys.remove path with
      | Sys_error _ -> ())
    (fun () ->
       let names_both label detail =
         List.iter
           (fun needle ->
              check bool (label ^ " names " ^ needle) true
                (String_util.contains_substring detail needle))
           [ "local.sample: max-concurrent = 2"; "mirror.sample: max-concurrent = 3" ]
       in
       (match Runtime.save_config_text ~runtime_config_path:path content with
        | Ok _receipt -> fail "a save with two allowances on one account should be refused"
        | Error detail -> names_both "the save" detail);
       let oc = open_out path in
       output_string oc content;
       close_out oc;
       match Runtime.init_default_degraded_report ~config_path:path with
       | Ok _ -> fail "a load with two allowances on one account should be refused"
       | Error error -> names_both "the load" (Runtime.strict_init_error_to_string error))
;;

let test_runtime_toml_separates_wizard_default_from_runtime_default_marker () =
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [models.sample]\n\
     api-name = \"sample\"\n\
     max-context = 1024\n\
     \n\
     [models.other]\n\
     api-name = \"other\"\n\
     max-context = 1024\n\
     \n\
     [local.sample]\n\
     is-default = true\n\
     \n\
     [local.other]\n\
     wizard-default = true\n\
     \n\
     [runtime]\n\
     default = \"local.sample\"\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    failf "runtime TOML should parse wizard-default separately:\n%s" rendered
  | Ok cfg ->
    let binding id =
      cfg.Runtime_schema.bindings
      |> List.find_opt (fun (binding : Runtime_schema.binding) ->
        String.equal (Runtime_schema.binding_key binding) id)
      |> function
      | Some binding -> binding
      | None -> failf "missing binding %s" id
    in
    let runtime_default = binding "local.sample" in
    let wizard_default = binding "local.other" in
    check bool "is-default remains runtime/default marker" true
      runtime_default.Runtime_schema.is_default;
    check bool "is-default does not imply wizard-default" false
      runtime_default.Runtime_schema.wizard_default;
    check bool "wizard-default does not imply is-default" false
      wizard_default.Runtime_schema.is_default;
    check bool "wizard-default parsed separately" true
      wizard_default.Runtime_schema.wizard_default

let render_parse_errors errs =
  errs
  |> List.map (fun (err : Runtime_toml.parse_error) ->
    Printf.sprintf "%s: %s" err.path err.message)
  |> String.concat "\n"
;;

(* [admission-priority-run-limit] is declared on the provider and orders the
   permit queue its [max-concurrent] makes. *)
let run_limit_config ~run_limit ~max_concurrent =
  Printf.sprintf
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     admission-priority-run-limit = %s\n\
     %s\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
    run_limit
    max_concurrent
;;

let run_limit_error_paths content =
  match Runtime_toml.parse_string content with
  | Ok _ -> failf "the run limit declaration should be refused"
  | Error errs -> List.map (fun (err : Runtime_toml.parse_error) -> err.path) errs
;;

let test_runtime_toml_parses_the_provider_priority_run_limit () =
  match
    Runtime_toml.parse_string
      (run_limit_config ~run_limit:"3" ~max_concurrent:"max-concurrent = 2")
  with
  | Error errs ->
    failf "a run limit beside max-concurrent should parse:\n%s"
      (render_parse_errors errs)
  | Ok cfg ->
    (match cfg.Runtime_schema.providers with
     | [ provider ] ->
       check (option int) "the provider carries the run limit" (Some 3)
         provider.Runtime_schema.admission_priority_run_limit
     | providers -> failf "expected one provider, got %d" (List.length providers))
;;

let test_runtime_toml_rejects_a_priority_run_limit_below_one () =
  check bool "names the offending key" true
    (List.exists
       (String.ends_with ~suffix:".admission-priority-run-limit")
       (run_limit_error_paths
          (run_limit_config ~run_limit:"0" ~max_concurrent:"max-concurrent = 2")))
;;

(* A binding without [max-concurrent] runs outside admission, so the run
   limit stays on the binding that has a permit queue. *)
let test_a_priority_run_limit_reaches_only_bindings_with_max_concurrent () =
  with_config_save_model_catalog @@ fun () ->
  let path = Filename.temp_file "priority_run_limit_" ".toml" in
  let oc = open_out path in
  output_string
    oc
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     admission-priority-run-limit = 3\n\
     \n\
     [models.sample]\n\
     api-name = \"sample\"\n\
     max-context = 1024\n\
     \n\
     [models.lane]\n\
     api-name = \"lane\"\n\
     max-context = 1024\n\
     \n\
     [local.sample]\n\
     max-concurrent = 2\n\
     \n\
     [local.lane]\n\
     \n\
     [runtime]\n\
     default = \"local.sample\"\n";
  close_out oc;
  Fun.protect
    ~finally:(fun () ->
      try Sys.remove path with
      | Sys_error _ -> ())
    (fun () ->
       match load_list_text ~config_path:path with
       | Error msg -> failf "a run limit with one admitted binding should load: %s" msg
       | Ok (runtimes, _default, _assignments, _media_failover, _lanes) ->
         let allowance id =
           match
             List.find_opt (fun (runtime : Runtime_instance.t) -> String.equal runtime.id id)
               runtimes
           with
           | None -> failf "runtime %s should load" id
           | Some runtime ->
             let config = agent_core_provider_config runtime in
             ( config.Llm_provider.Provider_config.max_concurrent_requests
             , config.admission_priority_run_limit )
         in
         check (pair (option int) (option int)) "the admitted binding carries the limit"
           (Some 2, Some 3) (allowance "local.sample");
         check (pair (option int) (option int)) "the unadmitted binding carries none"
           (None, None) (allowance "local.lane"))
;;

let test_runtime_toml_rejects_a_priority_run_limit_no_binding_can_use () =
  check (list string) "names the provider's key"
    [ "providers.local.admission-priority-run-limit" ]
    (run_limit_error_paths (run_limit_config ~run_limit:"3" ~max_concurrent:""))
;;

let test_runtime_toml_rejects_a_priority_run_limit_on_an_official_client () =
  check (list string) "names the provider's key"
    [ "providers.subscription.admission-priority-run-limit" ]
    (run_limit_error_paths
       "[providers.subscription]\n\
        protocol = \"claude-code\"\n\
        command = \"/usr/bin/true\"\n\
        admission-priority-run-limit = 3\n\
        max-concurrent = 2\n\
        \n\
        [runtime]\n\
        default = \"main\"\n\
        \n\
        [runtime.orders.main]\n\
        steps = [{ service = \"claude-code\", model = \"seeded\" }]\n\
        \n\
        [runtime.services.claude-code.models.seeded]\n\
        max-context = 1024\n")
;;

(* A binding declares a closed set of keys. A misspelled key must stop the
   load at its own path, not load as a binding without that key. *)
let binding_with_extra line =
  "[providers.local]\n\
   protocol = \"openai-compatible-http\"\n\
   endpoint = \"http://127.0.0.1:1/v1\"\n\
   \n\
   [models.sample]\n\
   api-name = \"sample\"\n\
   max-context = 1024\n\
   \n\
   [local.sample]\n\
   is-default = true\n"
  ^ line
  ^ "\n[runtime]\ndefault = \"local.sample\"\n"
;;

let test_runtime_toml_rejects_an_unknown_binding_key () =
  match Runtime_toml.parse_string (binding_with_extra "max-concurent = 2\n") with
  | Ok _ -> fail "a misspelled key must not load"
  | Error errs ->
    check bool "the error names the misspelled key" true
      (List.exists
         (fun (err : Runtime_toml.parse_error) ->
            String.equal err.path "local.sample.max-concurent")
         errs)
;;

(* The accepted keys are the keys the parsers read, so a step, its account and
   its model that declare them load and each value lands in its field. A read
   placed after the unknown-key check would refuse its own key and fail here. *)
let test_runtime_toml_accepts_every_binding_key_it_reads () =
  (* The Ollama options (repeat-penalty, repeat-last-n) load only on an
     ollama-http provider, so the step calls one. *)
  let toml =
    {|[providers.local]
protocol = "ollama-http"
endpoint = "http://127.0.0.1:11434"
enabled = true
max-concurrent = 2

[runtime]
default = "main"

[runtime.orders.main]
steps = [
  { service = "local", model = "sample", disable-parallel-tool-use = true, max-tokens = 128, keep-alive = "5m", num-ctx = 4096, repeat-penalty = 1.1, repeat-last-n = 64, return-progress = true },
]

[runtime.services.local.models.sample]
max-context = 1024
tools-support = false
price-input = 0.5
price-output = 1.5
|}
  in
  match Runtime_toml.parse_string toml with
  | Error errs ->
    fail
      (String.concat "; "
         (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ (b : Runtime_schema.binding) ] ->
       check bool "enabled" true b.enabled;
       check (option int) "max-concurrent" (Some 2) b.max_concurrent;
       check bool "disable-parallel-tool-use" true b.disable_parallel_tool_use;
       check (option int) "max-tokens" (Some 128) b.max_tokens;
       check (option (float 1e-9)) "price-input" (Some 0.5) b.price_input;
       check (option (float 1e-9)) "price-output" (Some 1.5) b.price_output;
       check (option string) "keep-alive" (Some "5m") b.keep_alive;
       check (option int) "num-ctx" (Some 4096) b.num_ctx;
       check (option (float 1e-9)) "repeat-penalty" (Some 1.1) b.repeat_penalty;
       check (option int) "repeat-last-n" (Some 64) b.repeat_last_n;
       check (option bool) "return-progress" (Some true) b.return_progress
     | _ -> fail "exactly one binding must parse")
;;

(* The same of a binding table, which has the markers of a default too. *)
let test_a_binding_table_accepts_every_key_it_reads () =
  let extra =
    "enabled = true\n\
     wizard-default = false\n\
     max-concurrent = 2\n\
     disable-parallel-tool-use = true\n\
     max-tokens = 128\n\
     price-input = 0.5\n\
     price-output = 1.5\n\
     keep-alive = \"5m\"\n\
     num-ctx = 4096\n\
     repeat-penalty = 1.1\n\
     repeat-last-n = 64\n\
     return-progress = true\n"
  in
  (* The Ollama options (repeat-penalty, repeat-last-n) load only on an
     ollama-http provider, so this binding is declared on one. *)
  let toml =
    "[providers.local]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [models.sample]\n\
     api-name = \"sample\"\n\
     max-context = 1024\n\
     \n\
     [local.sample]\n\
     is-default = true\n"
    ^ extra
    ^ "\n[runtime]\ndefault = \"local.sample\"\n"
  in
  match Runtime_toml.parse_string toml with
  | Error errs ->
    fail
      (String.concat "; "
         (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ (b : Runtime_schema.binding) ] ->
       check bool "enabled" true b.enabled;
       check bool "is-default" true b.is_default;
       check bool "wizard-default" false b.wizard_default;
       check (option int) "max-concurrent" (Some 2) b.max_concurrent;
       check bool "disable-parallel-tool-use" true b.disable_parallel_tool_use;
       check (option int) "max-tokens" (Some 128) b.max_tokens;
       check (option (float 1e-9)) "price-input" (Some 0.5) b.price_input;
       check (option (float 1e-9)) "price-output" (Some 1.5) b.price_output;
       check (option string) "keep-alive" (Some "5m") b.keep_alive;
       check (option int) "num-ctx" (Some 4096) b.num_ctx;
       check (option (float 1e-9)) "repeat-penalty" (Some 1.1) b.repeat_penalty;
       check (option int) "repeat-last-n" (Some 64) b.repeat_last_n;
       check (option bool) "return-progress" (Some true) b.return_progress
     | _ -> fail "exactly one binding must parse")
;;

let test_runtime_toml_rejects_a_table_inside_a_binding () =
  match Runtime_toml.parse_string (binding_with_extra "max-concurrent = 2\n\n[local.sample.alias]\nname = \"x\"\n") with
  | Ok _ -> fail "a table inside a binding must not load"
  | Error errs ->
    check bool "the error names the nested table" true
      (List.exists
         (fun (err : Runtime_toml.parse_error) -> String.equal err.path "local.sample.alias")
         errs)
;;

let test_runtime_toml_rejects_non_positive_max_concurrent () =
  let template n =
    Printf.sprintf
      "[providers.local]\n\
       protocol = \"openai-compatible-http\"\n\
       endpoint = \"http://127.0.0.1:1/v1\"\n\
       max-concurrent = %d\n\
       \n\
       [runtime]\n\
       default = \"main\"\n\
       \n\
       [runtime.orders.main]\n\
       steps = [{ service = \"local\", model = \"sample\" }]\n\
       \n\
       [runtime.services.local.models.sample]\n\
       max-context = 1024\n\
       tools-support = false\n"
      n
  in
  List.iter
    (fun n ->
       match Runtime_toml.parse_string (template n) with
       | Ok _ -> failf "max-concurrent = %d should be rejected" n
       | Error errs ->
         let rendered =
           errs
           |> List.map (fun (err : Runtime_toml.parse_error) ->
             Printf.sprintf "%s: %s" err.path err.message)
           |> String.concat "\n"
         in
         check bool (Printf.sprintf "error mentions max-concurrent for %d" n) true
           (String_util.contains_substring rendered "max-concurrent"))
    [ 0; -1 ]

(* No official client anywhere, so a configured command stays as configured
   ({!Runtime_official_cli_install.locate}); a case about the configuration
   should not read this machine's ~/.local/bin. A blank CODEX_INSTALL_DIR
   reads as unset, which is what the lookup asks. *)
let without_an_installed_client f =
  let home = Filename.temp_dir "masc-no-client-" "" in
  Fun.protect
    ~finally:(fun () -> Unix.rmdir home)
    (fun () ->
       Masc_test_deps.with_process_env "PATH" (Some "") (fun () ->
         Masc_test_deps.with_process_env "HOME" (Some home) (fun () ->
           Masc_test_deps.with_process_env "CODEX_INSTALL_DIR" (Some "") f)))
;;

let with_temp_runtime_toml content f =
  let path = Filename.temp_file "runtime" ".toml" in
  let oc = open_out path in
  output_string oc content;
  close_out oc;
  Fun.protect
    ~finally:(fun () ->
       (try Sys.remove path with
        | _ -> ())
       )
    (fun () -> f path)

let test_http_admission_account_parses_and_stays_out_of_person_credentials () =
  with_config_save_model_catalog @@ fun () ->
  let config value =
    let content =
      run_limit_config ~run_limit:"3" ~max_concurrent:"max-concurrent = 2" in
    String.concat "\n" (List.concat_map (function
      | "[providers.local]" as header -> [ header; "admission-account = " ^ value ]
      | line -> [ line ]) (String.split_on_char '\n' content))
  in
  List.iter (fun invalid ->
    check (list string) "malformed name points to the TOML key"
      [ "providers.local.admission-account" ] (run_limit_error_paths (config invalid)))
    [ "42"; "\"\""; "\" shared\""; "\"one\\ntwo\"" ];
  with_temp_runtime_toml (config "\"shared-plan\"") @@ fun path ->
  match load_list_text ~config_path:path with
  | Error detail -> failf "cannot materialize named account: %s" detail
  | Ok (runtimes, _, _, _, _) ->
    let runtime = List.find (fun (rt : Runtime_instance.t) -> String.equal rt.id "local.sample") runtimes in
    let host = agent_core_provider_config runtime in
    check (option string) "host calls carry the declared account" (Some "shared-plan")
      (Option.map Llm_provider.Provider_config.Admission_account.to_string host.admission_account);
    let owner = match Authz_types.Provider_account_id.of_string "personal-test-account" with
      | Ok id -> id | Error _ -> fail "invalid test account id" in
    let personal = Runtime_account_access.seal_person_api ~provider_account_id:owner host in
    check bool "the personal runtime has its own credential scope" true
      (Option.is_none (Runtime_account_access.api_declaration personal).admission_account);
    check bool "no host occupancy is attributed to a personal key" true
      (Option.is_none (Runtime_account_access.api_admission_snapshot personal))
;;

let with_fake_runtime_model_catalog f =
  let content =
    "[[models]]\n\
     model_id = \"chat\"\n\
     base = \"ollama\"\n\
     max_context_tokens = 1024\n\
     \n\
     [[models]]\n\
     model_id = \"libr\"\n\
     base = \"ollama\"\n\
     max_context_tokens = 1024\n\
     \n\
     [[models]]\n\
     model_id = \"no-cap\"\n\
     base = \"openai_chat\"\n\
     max_context_tokens = 1024\n\
     \n\
     [[models]]\n\
     model_id = \"capped\"\n\
     base = \"openai_chat\"\n\
     max_context_tokens = 1024\n"
  in
  let path = Filename.temp_file "agent_core-models" ".toml" in
  let oc = open_out path in
  output_string oc content;
  close_out oc;
  Fun.protect
    ~finally:(fun () ->
       (Llm_provider.Catalog_snapshot.reset ());
       (try Sys.remove path with
        | _ -> ())
       )
    (fun () ->
       match Llm_provider.Model_catalog.load_file path with
       | Error msg -> failf "fake AGENT_CORE model catalog should load: %s" msg
       | Ok catalog ->
         (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)) ~providers:(None)));
         f ())

let test_runtime_locality_uses_provider_schema () =
  let content =
    "[providers.local]\n\
     display-name = \"Local Ollama\"\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [providers.remote]\n\
     display-name = \"Remote API\"\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://api.example.com/v1\"\n\
     \n\
     [providers.remote.credentials]\n\
     type = \"env\"\n\
     key = \"REMOTE_API_KEY\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"chat\" }]\n\
     \n\
     [runtime.orders.remote]\n\
     steps = [{ service = \"remote\", model = \"remote\" }]\n\
     \n\
     [runtime.services.local.models.chat]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.services.remote.models.remote]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_temp_runtime_toml content @@ fun path ->
       match Runtime.init_default ~config_path:path with
       | Error msg -> failf "runtime init_default should load: %s" msg
       | Ok () ->
         check (option bool) "loopback no-auth runtime is local" (Some true)
           (Runtime.get_runtime_by_id "local.chat"
            |> Option.map Runtime_instance.is_local_runtime);
         check (option bool) "remote credentialed runtime is not local" (Some false)
           (Runtime.get_runtime_by_id "remote.remote"
            |> Option.map Runtime_instance.is_local_runtime);
         check (option bool) "unknown runtime locality is unknown" None
           (Runtime.get_runtime_by_id "missing.runtime"
            |> Option.map Runtime_instance.is_local_runtime))

(* The catalog answers for a model no table describes, once it has a row for
   the service. *)
let ollama_cloud_provider_row =
  "[[providers]]\n\
   id = \"ollama_cloud\"\n\
   kind = \"openai_compat\"\n\
   base_url = \"https://ollama.com/v1\"\n\
   request_path = \"/chat/completions\"\n\
   auth = \"none\"\n\
   capabilities_base = \"openai_chat\"\n\
   \n"

let test_runtime_capability_gate_uses_provider_qualified_catalog () =
  let catalog =
    ollama_cloud_provider_row
    ^ "[[models]]\n\
     model_id = \"shared-thinking\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 1024\n\
     supports_tools = true\n\
     supports_reasoning = true\n\
     thinking_control_format = \"chat_template_kwargs\"\n\
     preserve_thinking_control_format = \"chat_template_kwargs_preserve_thinking\"\n"
  in
  let runtime_toml =
    "[providers.ollama_cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://ollama.com/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"ollama_cloud\", model = \"shared-thinking\", thinking = true }]\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default_strict ~config_path:path with
         | Error msg ->
           failf
             "provider-qualified catalog row should satisfy strict runtime \
              capability gate: %s"
             msg
       | Ok () ->
         check (option bool) "provider-qualified preserve policy" None
           (Runtime_inference.for_runtime ~name:"ollama_cloud.shared-thinking-thinking-true")
             .Runtime_thinking_seed.preserve_thinking))

(* Proves F048: a Gemini-format provider resolves capabilities under its own
   [providers.<id>] label, the same way every other api_format does.
   [provider_config_from_declared_provider] used to retry a [None] override
   for Gemini_api | Vertex_gemini_api under the literal label "gemini" with
   the bare-row fallback on. For a provider named [my_gemini] whose own
   catalog row exists, the first lookup found that row and returned [None]
   (no runtime override to lay over it), so the retry then materialized the
   bare "gemini-probe" row as the override and shadowed the operator's
   provider-qualified row. Two rows share one model_id here and differ only
   in max_context_tokens: 1024 bare, 4096 under my_gemini. On origin/main the
   runtime reports 1024; with the retry deleted it reports 4096. *)
let test_gemini_provider_resolves_capabilities_under_its_own_label () =
  let catalog =
    "[[models]]\n\
     model_id = \"gemini-probe\"\n\
     base = \"gemini\"\n\
     max_context_tokens = 1024\n\
     \n\
     [[models]]\n\
     model_id = \"gemini-probe\"\n\
     provider_name = \"my_gemini\"\n\
     base = \"gemini\"\n\
     max_context_tokens = 4096\n\
     \n\
     [[providers]]\n\
     id = \"my_gemini\"\n\
     kind = \"gemini\"\n\
     base_url = \"https://generativelanguage.googleapis.com/v1beta\"\n\
     request_path = \"\"\n\
     auth = \"api-key\"\n\
     capabilities_base = \"gemini\"\n"
  in
  let runtime_toml =
    "[providers.my_gemini]\n\
     protocol = \"gemini-http\"\n\
     endpoint = \"https://generativelanguage.googleapis.com/v1beta\"\n\
     \n\
     [providers.my_gemini.credentials]\n\
     type = \"env\"\n\
     key = \"MY_GEMINI_API_KEY\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"my_gemini\", model = \"gemini-probe\" }]\n"
  in
  with_model_catalog_content catalog @@ fun () ->
  with_temp_runtime_toml runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Error error -> failf "gemini-http runtime should load: %s" error
    | Ok (_, default, _, _, _) ->
      check string "default id" "my_gemini.gemini-probe" default.id;
      let config = agent_core_provider_config default in
      check (option string) "capability label is the provider id"
        (Some "my_gemini") config.provider_id;
      (match Llm_provider.Provider_config.capabilities_for_config_model config with
       | None -> fail "my_gemini.gemini-probe must resolve capabilities"
       | Some caps ->
         check (option int) "my_gemini row wins over the bare gemini-probe row"
           (Some 4096) caps.max_context_tokens))

(* A signed Anthropic thinking block stays valid only while everything before it
   is unchanged. A Keeper's history is windowed and edited between requests, so
   a runtime on the Messages wire replays only the latest user turn's tool loop;
   a capability row that states its own replay stays authoritative. Seen live on
   2026-10-12: 294 log lines of "Invalid `signature` in `thinking` block" on the
   direct Anthropic runtime, each a 400 that retrying cannot clear.

   The step asks for no thinking. The replay policy does not read it, and a
   step that asks for it with no thinking-control policy for its provider is
   refused at load (#28447). *)
let anthropic_messages_runtime_toml =
  "[providers.my_claude]\n\
   kind = \"anthropic\"\n\
   request-path = \"/v1/messages\"\n\
   protocol = \"messages-http\"\n\
   endpoint = \"https://api.anthropic.com\"\n\
   \n\
   [providers.my_claude.credentials]\n\
   type = \"env\"\n\
   key = \"MY_CLAUDE_API_KEY\"\n\
   \n\
   [runtime]\n\
   default = \"main\"\n\
   \n\
   [runtime.orders.main]\n\
   steps = [{ service = \"my_claude\", model = \"claude-sonnet-5-5\" }]\n\
   \n\
   [runtime.services.my_claude.models.claude-sonnet-5-5]\n\
   max-context = 200000\n\
   tools-support = true\n\
   streaming = true\n\
   \n\
   [runtime.services.my_claude.models.claude-sonnet-5-5.capabilities]\n\
   max-output-tokens = 64000\n"

let anthropic_replay_policy_of_loaded_runtime () =
  with_temp_runtime_toml anthropic_messages_runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Error error -> failf "anthropic messages runtime should load: %s" error
    | Ok (_, default, _, _, _) ->
      (Llm_provider.Reasoning_dialect.for_provider_config
         (agent_core_provider_config default))
        .replay_policy)

let test_anthropic_runtime_replays_only_the_latest_turn_tool_loop () =
  check bool "default Anthropic runtime replays the latest user turn only" true
    (anthropic_replay_policy_of_loaded_runtime ()
     = Llm_provider.Reasoning_replay_contract
       .Tool_call_assistant_messages_latest_user_turn)

let test_anthropic_catalog_row_replay_stays_authoritative () =
  let catalog =
    "[[models]]\n\
     model_id = \"claude-sonnet-5-5\"\n\
     provider_name = \"my_claude\"\n\
     base = \"anthropic\"\n\
     reasoning_replay = \"preserve_always\"\n"
  in
  with_model_catalog_content catalog @@ fun () ->
  check bool "a row that states preserve_always keeps replaying every turn" true
    (anthropic_replay_policy_of_loaded_runtime ()
     = Llm_provider.Reasoning_replay_contract.All_assistant_messages)

(* Seen live 2026-10-19: an operator-own Anthropic endpoint (a second account
   id the catalog answers no policy for) reads no thinking-control policy, so
   every Keeper turn on it failed before dispatch with "has no
   catalog-declared Anthropic thinking-control policy" once it was to think.
   The deployment now states the policy its endpoint speaks; the catalog stays
   the authority wherever it answers. *)
let anthropic_operator_own_policy_runtime_toml ~policy_line =
  "[providers.my_claude]\n\
   kind = \"anthropic\"\n\
   request-path = \"/v1/messages\"\n\
   protocol = \"messages-http\"\n\
   endpoint = \"https://api.anthropic.com\"\n\
   \n\
   [providers.my_claude.credentials]\n\
   type = \"env\"\n\
   key = \"MY_CLAUDE_API_KEY\"\n\
   \n\
   [runtime]\n\
   default = \"main\"\n\
   \n\
   [runtime.orders.main]\n\
   steps = [{ service = \"my_claude\", model = \"claude-sonnet-5-5\", thinking = true }]\n\
   \n\
   [runtime.services.my_claude.models.claude-sonnet-5-5]\n\
   max-context = 200000\n\
   tools-support = true\n\
   thinking-support = true\n\
   streaming = true\n\
   \n\
   [runtime.services.my_claude.models.claude-sonnet-5-5.capabilities]\n\
   max-output-tokens = 64000\n\
   " ^ policy_line ^ "\n"

(* A bare row the provider cannot read: the policy below differs from every
   declaration in these tests on purpose, so a resolved value proves the
   deployment override answered rather than a leaked bare row. *)
let bare_sonnet_row_without_a_readable_provider =
  "[[models]]\n\
   model_id = \"claude-sonnet-5-5\"\n\
   base = \"anthropic\"\n\
   anthropic_thinking_control = \"adaptive_between_tools\"\n\
   max_context_tokens = 1000000\n"

let catalog_answers_no_policy_for_my_claude () =
  check bool "the catalog answers no policy for this provider" true
    (Option.is_none
       (Llm_provider.Capabilities.anthropic_thinking_control_for_provider_model_id
          ~provider:(Llm_provider.Model_catalog.Declared_provider "my_claude")
          ~model_id:"claude-sonnet-5-5"))

let test_operator_own_anthropic_policy_admits_explicit_thinking () =
  let runtime_toml =
    anthropic_operator_own_policy_runtime_toml
      ~policy_line:"anthropic-thinking-control = \"always_adaptive\""
  in
  with_model_catalog_content bare_sonnet_row_without_a_readable_provider @@ fun () ->
  catalog_answers_no_policy_for_my_claude ();
  with_temp_runtime_toml runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Error error -> failf "operator-own anthropic runtime should load: %s" error
    | Ok (_, default, _, _, _) ->
      let config = agent_core_provider_config default in
      check bool "the declaration reaches the config override" true
        (config.Llm_provider.Provider_config.model_anthropic_thinking_control_override
         = Some Llm_provider.Capabilities.Anthropic_always_adaptive);
      check bool "the declared policy resolves on the config" true
        (Llm_provider.Provider_config.anthropic_thinking_control config
         = Some Llm_provider.Capabilities.Anthropic_always_adaptive);
      (match
         Llm_provider.Backend_anthropic.validate_nonexact_thinking_controls
           { config with Llm_provider.Provider_config.enable_thinking = Some true }
       with
       | Ok () -> ()
       | Error reason -> failf "explicit thinking should be admitted: %s" reason))

let test_operator_own_anthropic_without_policy_still_refuses_explicit_thinking () =
  with_model_catalog_content bare_sonnet_row_without_a_readable_provider @@ fun () ->
  with_temp_runtime_toml
    (anthropic_operator_own_policy_runtime_toml ~policy_line:"")
    (fun path ->
      match Runtime.load_list ~config_path:path with
      | Error
          (Runtime_config_error.Orders_refused
             [ Runtime_config_error.Step_refused
                 { order; index; fault = Runtime_config_error.Request_refused _; _ }
             ]) ->
        check (pair string int) "a step that asks for thinking is refused at load"
          ("main", 0) (order, index)
      | Error failure ->
        failf "refused for another reason: %s"
          (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
      | Ok _ -> fail "a step asking for thinking without a policy loaded");
  with_temp_runtime_toml anthropic_messages_runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Error error -> failf "operator-own anthropic runtime should load: %s" error
    | Ok (_, default, _, _, _) ->
      let config = agent_core_provider_config default in
      check bool "no policy resolves without a declaration" true
        (Option.is_none (Llm_provider.Provider_config.anthropic_thinking_control config));
      (match
         Llm_provider.Backend_anthropic.validate_nonexact_thinking_controls
           { config with Llm_provider.Provider_config.enable_thinking = Some true }
       with
       | Ok () -> fail "explicit thinking without a policy must still be refused"
       | Error _ -> ()))

let test_operator_own_anthropic_policy_admitted_without_a_catalog_policy () =
  let catalog =
    "[[models]]\n\
     model_id = \"claude-sonnet-5-5\"\n\
     provider_name = \"my_claude\"\n\
     base = \"anthropic\"\n\
     max_context_tokens = 200000\n"
  in
  let runtime_toml =
    anthropic_operator_own_policy_runtime_toml
      ~policy_line:"anthropic-thinking-control = \"always_adaptive\""
  in
  with_model_catalog_content catalog @@ fun () ->
  catalog_answers_no_policy_for_my_claude ();
  with_temp_runtime_toml runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Error error -> failf "a row without a policy must not block the declaration: %s" error
    | Ok (_, default, _, _, _) ->
      let config = agent_core_provider_config default in
      check bool "the declared policy resolves on the config" true
        (Llm_provider.Provider_config.anthropic_thinking_control config
         = Some Llm_provider.Capabilities.Anthropic_always_adaptive))

let test_operator_own_anthropic_policy_restatement_is_refused () =
  let catalog =
    "[[models]]\n\
     model_id = \"claude-sonnet-5-5\"\n\
     provider_name = \"my_claude\"\n\
     base = \"anthropic\"\n\
     anthropic_thinking_control = \"adaptive_default\"\n\
     max_context_tokens = 200000\n"
  in
  let runtime_toml =
    anthropic_operator_own_policy_runtime_toml
      ~policy_line:"anthropic-thinking-control = \"adaptive_between_tools\""
  in
  with_model_catalog_content catalog @@ fun () ->
  with_temp_runtime_toml runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Ok _ -> fail "restating a catalog-declared policy must fail the load"
    | Error error ->
      check bool "the refusal names the catalog row" true
        (String_util.contains_substring error "already declares a policy"))

let test_anthropic_thinking_control_on_foreign_wire_is_refused () =
  let catalog =
    "[[models]]\n\
     model_id = \"probe-model\"\n\
     provider_name = \"local\"\n\
     base = \"openai_chat\"\n\
     max_context_tokens = 1024\n"
  in
  let runtime_toml =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"probe-model\" }]\n\
     \n\
     [runtime.services.local.models.probe-model]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.services.local.models.probe-model.capabilities]\n\
     anthropic-thinking-control = \"adaptive_default\"\n"
  in
  with_model_catalog_content catalog @@ fun () ->
  with_temp_runtime_toml runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Ok _ -> fail "an Anthropic-only declaration on another wire must fail the load"
    | Error error ->
      check bool "the refusal names the Anthropic wire" true
        (String_util.contains_substring error "only the Anthropic wire"))

let test_anthropic_thinking_control_rejects_unknown_value () =
  let runtime_toml =
    anthropic_operator_own_policy_runtime_toml
      ~policy_line:"anthropic-thinking-control = \"always\""
  in
  match Runtime_toml.parse_string runtime_toml with
  | Ok _ -> fail "an unknown policy value must fail the load"
  | Error errors ->
    check bool "the refusal names the bad key" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String_util.contains_substring error.message "unknown anthropic-thinking-control")
         errors)

let parsed_probe_policy ~policy_line =
  let runtime_toml = anthropic_operator_own_policy_runtime_toml ~policy_line in
  match Runtime_toml.parse_string runtime_toml with
  | Error errors ->
    failf "policy line %S should parse: %s" policy_line
      (errors
       |> List.map (fun (error : Runtime_toml.parse_error) -> error.message)
       |> String.concat "; ")
  | Ok cfg ->
    (match (described_model_spec cfg).Runtime_schema.capabilities with
     | None -> fail "probe capabilities should parse"
     | Some caps -> caps.Runtime_schema.anthropic_thinking_control)

let test_anthropic_thinking_control_accepts_both_spellings () =
  List.iter
    (fun policy_line ->
       check bool (Printf.sprintf "%S parses" policy_line) true
         (parsed_probe_policy ~policy_line
          = Some Runtime_schema.Anthropic_always_adaptive))
    [ "anthropic-thinking-control = \"always_adaptive\""
    ; "anthropic-thinking-control = \"always-adaptive\""
    ; "anthropic-thinking-control = \" Always_Adaptive \""
    ]

let test_anthropic_thinking_control_on_official_client_is_refused () =
  let content =
    "[providers.subscription]\n\
     protocol = \"claude-code\"\n\
     command = \"/usr/bin/true\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"claude-code\", model = \"seeded\" }]\n\
     \n\
     [runtime.services.claude-code.models.seeded]\n\
     max-context = 1024\n\
     \n\
     [runtime.services.claude-code.models.seeded.capabilities]\n\
     anthropic-thinking-control = \"adaptive_default\"\n"
  in
  match Runtime_toml.parse_string content with
  | Error errors ->
    failf "official-client runtime should parse: %s"
      (errors
       |> List.map (fun (error : Runtime_toml.parse_error) -> error.message)
       |> String.concat "; ")
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       (match execution_for_binding cfg binding with
        | Ok _ -> fail "an unread declaration on an official client must be refused"
        | Error reason ->
          check bool "the refusal names the official client" true
            (String_util.contains_substring reason "official-client runtime"))
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

let test_runtime_toml_enabled_defaults_true () =
  let runtime_toml =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string runtime_toml with
  | Error errors ->
    failf "enabled defaults should parse: %s"
      (errors
       |> List.map (fun (error : Runtime_toml.parse_error) -> error.message)
       |> String.concat "; ")
  | Ok cfg ->
    (match cfg.Runtime_schema.providers, cfg.Runtime_schema.bindings with
     | [ provider ], [ binding ] ->
       check bool "provider enabled by default" true provider.enabled;
       check bool "binding enabled by default" true binding.enabled
     | providers, bindings ->
       failf
         "expected one provider and one binding, got %d and %d"
         (List.length providers)
         (List.length bindings))
;;

let test_runtime_provider_disable_excludes_its_bindings () =
  let runtime_toml =
    "[providers.active]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [providers.dormant]\n\
     enabled = false\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:2/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [\n\
     \  { service = \"active\", model = \"sample\" },\n\
     \  { service = \"dormant\", model = \"sample\", accounts = [\"dormant\"] },\n\
     ]\n\
     \n\
     [runtime.services.active.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.services.dormant.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  with_temp_runtime_toml runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Error msg -> failf "disabled provider should not block active runtime: %s" msg
    | Ok (runtimes, _, _, _, _) ->
      check (list string) "materialized runtime ids" [ "active.sample" ]
        (List.map (fun (runtime : Runtime_instance.t) -> runtime.id) runtimes))
;;

let test_runtime_binding_disable_excludes_only_that_binding () =
  let runtime_toml =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [models.good]\n\
     api-name = \"good\"\n\
     max-context = 1024\n\
     \n\
     [models.disabled]\n\
     api-name = \"disabled\"\n\
     max-context = 1024\n\
     \n\
     [local.good]\n\
     [local.disabled]\n\
     enabled = false\n\
     \n\
     [runtime]\n\
     default = \"local.good\"\n"
  in
  with_temp_runtime_toml runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Error msg -> failf "disabled binding should not block active runtime: %s" msg
    | Ok (runtimes, _, _, _, _) ->
      check (list string) "materialized runtime ids" [ "local.good" ]
        (List.map (fun (runtime : Runtime_instance.t) -> runtime.id) runtimes));
  let referenced_runtime_toml =
    runtime_toml
    ^ "\n[runtime.assignments]\nkeeper_a = \"local.disabled\"\n"
  in
  with_temp_runtime_toml referenced_runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Ok _ -> failf "assignment to explicitly disabled runtime should be rejected"
    | Error msg ->
      check bool "error mentions assignment table" true
        (String_util.contains_substring msg "[runtime.assignments].keeper_a");
      check bool "error mentions disabled runtime id" true
        (String_util.contains_substring msg "local.disabled");
      check bool "error identifies configured disable" true
        (String_util.contains_substring msg "disabled by runtime.toml"))
;;

(* verifier_exact slots are read twice: the exact registry admits them against
   the AGENT_CORE catalog, and completion-authority judgement admits each one
   as a configured direct runtime (Runtime.verifier_exact_slot_admission) and
   dispatches that id alone. A slot that satisfies the catalog and names no
   configured runtime used to load, then fail at every judgement — 113 of them
   on 2026-09-02. *)
let exact_lane_runtime_toml ~lane ~slot =
  Printf.sprintf
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     exact-body-timeout-s = 120.0\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.exact_output_lanes.%s]\n\
     slots = [\"local.sample\", %S]\n"
    lane
    slot
;;

let test_off_exact_lanes_retain_unavailable_candidates () =
  let resolver = match Exact_output.load_resolver_snapshot
    ~catalog:(Exact_output.Embedded_with_targets []) () with
    | Ok value -> value | Error _ -> fail "empty resolver snapshot did not load" in
  let admission text =
    let config = match Runtime_toml.parse_string text with
      | Ok value -> value | Error _ -> fail "dormant lane TOML did not parse" in
    Runtime_exact_output_registry.check_publication ~cli_runtime_ids:[] ~required_lane_ids:[]
      ~lanes:config.exact_output_lane_decls resolver in
  List.iter (fun lane ->
    let active = exact_lane_runtime_toml ~lane ~slot:"local.absent" in
    let off = Toml_line_editor.edit_table_bool active
      ~path:("runtime.exact_output_lanes." ^ lane) ~key:"enabled" ~value:false |> Result.get_ok in
    with_temp_runtime_toml off (fun path ->
      match load_list_text ~config_path:path with
      | Ok _ -> ()
      | Error error -> failf "off %s rejected dormant candidates: %s" lane error);
    check bool "unavailable well-formed dormant targets remain admissible" true (Result.is_ok (admission off));
    let malformed = exact_lane_runtime_toml ~lane ~slot:"../target"
      |> fun text -> Toml_line_editor.edit_table_bool text
        ~path:("runtime.exact_output_lanes." ^ lane) ~key:"enabled" ~value:false |> Result.get_ok in
    (match admission malformed with
     | Error (Runtime_exact_output_registry.Invalid_lane_slot {cause=Exact_output.Invalid_target_ref;_}) -> ()
     | _ -> failf "off %s did not reject malformed target reference through publication admission" lane);
    with_temp_runtime_toml active (fun path ->
      match load_list_text ~config_path:path with
      | Error _ -> ()
      | Ok _ -> failf "enabled %s admitted a slot that names no runtime" lane))
    ["librarian_exact"; "verifier_exact"]
;;

let test_verifier_exact_slot_must_name_a_configured_route () =
  with_temp_runtime_toml
    (exact_lane_runtime_toml ~lane:"verifier_exact" ~slot:"local.absent")
    (fun path ->
       match load_list_text ~config_path:path with
       | Ok _ ->
         failf "a verifier_exact slot naming no configured runtime should be rejected"
       | Error msg ->
         check bool "error names the lane's slots" true
           (String_util.contains_substring
              msg
              "[runtime.exact_output_lanes.verifier_exact].slots");
         check bool "error names the unresolved id" true
           (String_util.contains_substring msg "local.absent"))
;;

(* (#38779) An exact slot on an HTTP
   provider without [exact-body-timeout-s] used to load as valid and then be
   refused on every request, falling to the next slot with one WARN per request
   that named neither the key nor where it goes. The provider below declares
   [connect-timeout-s] on purpose: that deadline ends at the response headers
   and must not be read as enough. *)
let exact_deadline_body_timeout_s = 120.0

let exact_deadline_runtime_toml ~body_timeout ~lane =
  Printf.sprintf
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     connect-timeout-s = 30.0\n\
     %s\n\
     [providers.subscription]\n\
     protocol = \"claude-code\"\n\
     command = \"/usr/bin/true\"\n\
     max-concurrent = 2\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.orders.seeded]\n\
     steps = [{ service = \"claude-code\", model = \"seeded\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.services.claude-code.models.seeded]\n\
     max-context = 200000\n\
     \n\
     %s"
    (match body_timeout with
     | None -> ""
     | Some seconds ->
       Printf.sprintf "%s = %.1f\n" Runtime_schema.exact_body_timeout_s_key seconds)
    lane
;;

let http_slot_lane =
  "[runtime.exact_output_lanes.librarian_exact]\nslots = [\"local.sample\"]\n"
;;

(* Two lanes on the same deadline-less provider, so a report that stops at
   the first slot shows up as one entry where two are owed. *)
let two_http_slot_lanes =
  http_slot_lane
  ^ "\n[runtime.exact_output_lanes.hitl_auto_judge]\nslots = [\"local.sample\"]\n"
;;

(* Load the file the way boot does and hand back the degraded record it left,
   with the runtime state restored afterwards. *)
let gaps_after_boot_load content =
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore snapshot) @@ fun () ->
  with_temp_runtime_toml content (fun path ->
    (match Runtime.init_default ~config_path:path with
     | Ok () -> ()
     | Error detail -> failf "boot must not refuse the file for rule 3: %s" detail);
    ( Runtime.exact_slot_body_deadline_gaps ()
    , Runtime.startup_degradation_to_yojson
        ~exact_slots:(Runtime.exact_slot_degradation ())
        ~exact_registry_stale:(Runtime.exact_output_registry_stale ())
        (Runtime.startup_degradation ()) ))
;;

let gap_triples gaps =
  List.map
    (fun (gap : Runtime_config_error.exact_slot_body_deadline_gap) ->
       Printf.sprintf "%s/%s/%s" (Runtime_schema.exact_lane_key gap.owner) gap.slot_id gap.provider_id)
    gaps
;;

(* Boot does not stop for rule 3 (owner decision, #38779): the file loads,
   and every offending slot is kept as a degraded record the startup report
   names, with the key to add. *)
let test_exact_slot_without_body_deadline_loads_degraded () =
  let gaps, report =
    gaps_after_boot_load
      (exact_deadline_runtime_toml ~body_timeout:None ~lane:two_http_slot_lanes)
  in
  check (list string) "every offending lane, slot and provider is recorded"
    [ "librarian_exact/local.sample/local"; "hitl_auto_judge/local.sample/local" ]
    (gap_triples gaps);
  let open Yojson.Safe.Util in
  check string "the startup report is degraded" "degraded"
    (report |> member "status" |> to_string);
  check string "and says why" "exact_slot_body_deadline_absent"
    (report |> member "terminal_reason" |> to_string);
  check int "and lists each slot" 2
    (report |> member "exact_slot_body_deadline_gaps" |> to_list |> List.length);
  check bool "the message names the key to add" true
    (String_util.contains_substring
       (report |> member "message" |> to_string)
       Runtime_schema.exact_body_timeout_s_key)
;;

let test_exact_slot_with_body_deadline_loads () =
  let gaps, report =
    gaps_after_boot_load
      (exact_deadline_runtime_toml
         ~body_timeout:(Some exact_deadline_body_timeout_s)
         ~lane:two_http_slot_lanes)
  in
  check (list string) "a declared body deadline leaves nothing out" [] (gap_triples gaps);
  check string "and the startup report stays ok" "ok"
    Yojson.Safe.Util.(report |> member "status" |> to_string)
;;

(* Official clients are not HTTP targets: the rule reads the HTTP runtimes
   among [slots] only, so the same provider without the key records nothing
   when the lane walks an official client. *)
let test_exact_cli_slots_carry_no_body_deadline_rule () =
  let gaps, _report =
    gaps_after_boot_load
      (exact_deadline_runtime_toml
         ~body_timeout:None
         ~lane:
           "[runtime.exact_output_lanes.librarian_exact]\n\
            slots = [\"subscription.seeded\"]\n")
  in
  check (list string) "CLI slots carry no body deadline rule" [] (gap_triples gaps)
;;

let test_saving_an_exact_slot_without_body_deadline_is_refused () =
  with_config_save_model_catalog @@ fun () ->
  let baseline =
    exact_deadline_runtime_toml
      ~body_timeout:(Some exact_deadline_body_timeout_s)
      ~lane:""
  in
  let refused = exact_deadline_runtime_toml ~body_timeout:None ~lane:two_http_slot_lanes in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore snapshot) @@ fun () ->
  with_temp_runtime_toml baseline (fun path ->
    (match Runtime.save_config_text ~runtime_config_path:path refused with
     | Ok _receipt -> fail "a save that leaves an exact slot without a body deadline must fail"
     | Error detail ->
       List.iter
         (fun lane_table ->
            check bool ("the refusal names " ^ lane_table) true
              (String_util.contains_substring detail lane_table))
         [ "[runtime.exact_output_lanes.librarian_exact]"
         ; "[runtime.exact_output_lanes.hitl_auto_judge]"
         ];
       check bool "the refusal names the missing key" true
         (String_util.contains_substring detail Runtime_schema.exact_body_timeout_s_key));
    check string "the refused save leaves the file as it was" baseline
      (Fs_compat.load_file path))
;;

let test_saving_off_lane_without_body_deadline_preserves_candidates () =
  with_config_save_model_catalog @@ fun () ->
  let baseline = exact_deadline_runtime_toml
    ~body_timeout:(Some exact_deadline_body_timeout_s) ~lane:"" in
  let dormant = exact_deadline_runtime_toml ~body_timeout:None
    ~lane:"[runtime.exact_output_lanes.librarian_exact]\nenabled = false\nslots = [\"local.sample\"]\n" in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore snapshot) @@ fun () ->
  with_temp_runtime_toml baseline (fun path ->
    (match Runtime.save_config_text ~runtime_config_path:path dormant with
     | Ok _ -> ()
     | Error error -> failf "off HTTP lane deadline blocked save: %s" error);
    check string "save retains the exact off declaration" dormant (Fs_compat.load_file path))
;;

(* Owner rule: never a hard gate on keeper actions. A file that already
   carries a gap on disk keeps saving for unrelated edits -- a keeper
   assignment here -- because boot already keeps that gap as degraded. *)
let save_over_on_disk ~on_disk text =
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore snapshot) @@ fun () ->
  with_temp_runtime_toml on_disk (fun path ->
    let result = Runtime.save_config_text ~runtime_config_path:path text in
    result, Fs_compat.load_file path)
;;

let gap_on_disk = exact_deadline_runtime_toml ~body_timeout:None ~lane:http_slot_lane

let test_an_existing_gap_does_not_block_an_unrelated_save () =
  with_config_save_model_catalog @@ fun () ->
  let assigned = gap_on_disk ^ "\n[runtime.assignments]\nkeeper_a = \"main\"\n" in
  match save_over_on_disk ~on_disk:gap_on_disk assigned with
  | Ok _receipt, written -> check string "the assignment is written" assigned written
  | Error detail, _ -> failf "a gap already on disk must not block this save: %s" detail
;;

let test_a_save_adding_a_gap_names_only_the_added_one () =
  with_config_save_model_catalog @@ fun () ->
  let added = exact_deadline_runtime_toml ~body_timeout:None ~lane:two_http_slot_lanes in
  match save_over_on_disk ~on_disk:gap_on_disk added with
  | Ok _, _ -> fail "a save adding a gap must be refused"
  | Error detail, written ->
    check bool "the added lane is named" true
      (String_util.contains_substring detail "[runtime.exact_output_lanes.hitl_auto_judge]");
    check bool "the gap already on disk is not" false
      (String_util.contains_substring detail "[runtime.exact_output_lanes.librarian_exact]");
    check string "nothing is written" gap_on_disk written
;;

(* F5: catalog degradation and gaps together. terminal_reason keeps naming
   the catalog, and the reasons the health rollup reads name both. *)
let test_catalog_and_gap_degradation_name_both_reasons () =
  let degradation : Runtime.startup_degradation =
    { report =
        { config_path = "runtime.toml"
        ; missing_models =
            [ { runtime_id = "local.missing"
              ; provider_id = "local"
              ; provider_label = "local"
              ; model_id = "missing"
              }
            ]
        }
    ; configured_default_runtime_id = "local.sample"
    ; disabled_runtime_ids = [ "local.missing" ]
    ; unavailable_assignments = []
    }
  in
  let exact_slots : Runtime_config_error.exact_slot_degradation =
    { gaps = [ { owner = Runtime_schema.Builtin Standalone_lane.Librarian; slot_id = "local.sample"; provider_id = "local" } ]
    ; emptied_lane_ids = [ "librarian_exact" ]
    }
  in
  let json = Runtime.startup_degradation_to_yojson ~exact_slots ~exact_registry_stale:None (Some degradation) in
  let open Yojson.Safe.Util in
  check string "terminal_reason keeps the catalog" "missing_agent_core_catalog_models"
    (json |> member "terminal_reason" |> to_string);
  check (list string) "the reasons name both causes"
    [ "missing_agent_core_catalog_models"; "exact_slot_body_deadline_absent" ]
    (json |> member "operator_action_reasons" |> to_list |> List.map to_string);
  check (list string) "the emptied lane is listed" [ "librarian_exact" ]
    (json |> member "exact_lanes_emptied_by_body_deadline_gaps" |> to_list
     |> List.map to_string);
  let rollup =
    Server_health_rollup.operator_summary
      ~sections:[]
      ~runtime_startup_degradation:json
      ~keeper_config_schema_status:"ok"
      ~keeper_config_schema_blocking:false
      ~keeper_config_schema_terminal_reason:""
      ~keeper_config_operator_action_required:false
  in
  check bool "the health rollup names the gaps" true
    (List.mem
       "runtime_startup_degradation:exact_slot_body_deadline_absent"
       rollup.Server_health_rollup.operator_action_reasons)
;;

(* masc#28403. The runtime this declares — [local.typo] — cannot exist, because
   no [models.typo] row does. Nothing references it, which is the whole point:
   before this was a load error the only way a dangling binding surfaced was an
   assignment / route / lane naming it, so an unreferenced one vanished in
   silence. A live [local_llama_server.qwen3-6-35b-uncensored] binding did
   exactly that for an unknown length of time, and was found only by parsing the
   TOML with a separate script. *)
let test_binding_naming_an_undeclared_model_fails_the_load () =
  let runtime_toml =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [models.good]\n\
     api-name = \"good\"\n\
     max-context = 1024\n\
     \n\
     [local.good]\n\
     [local.typo]\n\
     \n\
     [runtime]\n\
     default = \"local.good\"\n"
  in
  with_temp_runtime_toml runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Ok (runtimes, _, _, _, _) ->
      failf
        "binding naming an undeclared model must fail the load; got runtimes [%s]"
        (String.concat "; " (List.map (fun (r : Runtime_instance.t) -> r.id) runtimes))
    | Error msg ->
      check bool "error names the dangling binding" true
        (String_util.contains_substring msg "local.typo");
      check bool "error names the missing model row" true
        (String_util.contains_substring msg "[models.typo]"))
;;

(* The other half of masc#28403: the binding namespace is now the set of
   declared providers, not "every top-level table that is not reserved". Both
   tables below exist in the live runtime.toml and are read by other parsers;
   under the old exclusion rule each parsed as a binding whose provider did not
   exist, which is why an unresolved binding had to be dropped quietly for boot
   to survive at all. If this test fails with a dangling-binding error, the
   namespace has been re-opened and the check above is load-bearing for config
   sections it was never meant to judge. *)
let test_non_provider_namespaces_are_not_bindings () =
  let runtime_toml =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [voice.local_playback]\n\
     enabled = true\n\
     \n\
     [fusion.presets]\n\
     quorum = \"three\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"good\" }]\n\
     \n\
     [runtime.services.local.models.good]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  with_temp_runtime_toml runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Error msg -> failf "non-provider namespaces must not be bindings: %s" msg
    | Ok (runtimes, _, _, _, _) ->
      check (list string) "only the declared provider binds a runtime"
        [ "local.good" ]
        (List.map (fun (runtime : Runtime_instance.t) -> runtime.id) runtimes))
;;

(* RFC-0206 §2.1 is unchanged by the above: a binding MASC is told not to run is
   still excluded rather than fatal. Only a dangling reference — a runtime that
   cannot exist — is fatal, so this asserts the two classes stayed apart rather
   than the load simply becoming stricter. *)
let test_deliberate_disable_is_still_a_tolerated_drop () =
  let runtime_toml =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [providers.dormant]\n\
     enabled = false\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:2/v1\"\n\
     \n\
     [models.good]\n\
     api-name = \"good\"\n\
     max-context = 1024\n\
     \n\
     [local.good]\n\
     [local.off]\n\
     enabled = false\n\
     [dormant.good]\n\
     \n\
     [models.off]\n\
     api-name = \"off\"\n\
     max-context = 1024\n\
     \n\
     [runtime]\n\
     default = \"local.good\"\n"
  in
  with_temp_runtime_toml runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Error msg -> failf "deliberate disables must not fail the load: %s" msg
    | Ok (runtimes, _, _, _, _) ->
      check (list string) "disabled binding and disabled provider are excluded"
        [ "local.good" ]
        (List.map (fun (runtime : Runtime_instance.t) -> runtime.id) runtimes))
;;

(* [Provider_not_declared] is unreachable from TOML once the namespace is closed
   — a table under an undeclared provider is no longer read as a binding at all
   — so it is exercised at its own boundary rather than left as a variant no
   test constructs. *)
let test_of_binding_reports_an_undeclared_provider () =
  let cfg =
    { Runtime_schema.providers = []
    ; models = []
    ; bindings = []
    ; default_runtime_id = None
    ; keeper_assignments = []
    ; media = Runtime_schema.empty_media_overrides
    ; lane_decls = []
    ; orders = Runtime_schema.no_orders
    ; exact_output_lane_decls = []
    ; exec_ssh_endpoints = []; exec_ssh_endpoint_notes = []
    ; browser = Browser_configuration.none; machines = Machine_configuration.default; operator_keeper_readers = Runtime_keeper_readers.Admins; spare_lane_id = None; media_readers = []; typesafeai = Masc_test_deps.shipped_typesafeai ()
    ; egress_allowlists = []
    ; lsp_servers = []
    }
  in
  let binding =
    { Runtime_schema.provider_id = "absent"
    ; model_id = "whatever"
    ; table_key = Some "whatever"
    ; enabled = true
    ; is_default = false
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
  in
  match Runtime_instance.of_binding cfg binding with
  | Ok _ -> fail "binding with an undeclared provider must not materialize"
  | Error (Runtime_config_error.Provider_not_declared id) ->
    check string "reports the provider it could not find" "absent" id
  | Error other ->
    failf
      "expected Provider_not_declared, got %s"
      (Runtime_config_error.string_of_drop_reason other)
;;

let test_runtime_toml_rejects_non_boolean_enabled () =
  let runtime_toml =
    "[providers.local]\n\
     enabled = \"no\"\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string runtime_toml with
  | Ok _ -> failf "a non-boolean enabled field should be rejected"
  | Error errors ->
    check bool "provider enabled path" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String.equal error.path "providers.local.enabled")
         errors)
;;

let test_a_binding_table_rejects_non_boolean_enabled () =
  let runtime_toml =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [models.sample]\n\
     api-name = \"sample\"\n\
     max-context = 1024\n\
     \n\
     [local.sample]\n\
     enabled = 0\n\
     \n\
     [runtime]\n\
     default = \"local.sample\"\n"
  in
  match Runtime_toml.parse_string runtime_toml with
  | Ok _ -> failf "a non-boolean enabled field should be rejected"
  | Error errors ->
    check bool "binding enabled path" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String.equal error.path "local.sample.enabled")
         errors)
;;

(* One validator now decides every [runtime] field that names a routing target
   (keeper assignments, the route ids, media_failover entries), so the properties
   that were spread across three functions are asserted together.

   Two things can break in a merge like this and neither shows up as a type error.
   The diagnostics can collapse into one generic message, leaving the operator
   without the field that is wrong; and the two resolution domains can collapse
   into one, which would pass any "does the id resolve" test while admitting a
   lane id at a site whose consumer looks only among runtimes — a config that
   loads and then cannot route. *)
let routing_reference_base =
  "[providers.local]\n\
   protocol = \"openai-compatible-http\"\n\
   endpoint = \"http://127.0.0.1:1/v1\"\n\
   \n\
   [runtime]\n\
   default = \"main\"\n\
   \n\
   [runtime.orders.main]\n\
   steps = [{ service = \"local\", model = \"good\" }]\n\
   \n\
   [runtime.services.local.models.good]\n\
   max-context = 1024\n\
   tools-support = false\n"

let load_error_of_runtime_toml ~what content =
  with_temp_runtime_toml content (fun path ->
    match load_list_text ~config_path:path with
    | Ok _ -> failf "%s should be rejected at load" what
    | Error msg -> msg)

let test_every_routing_field_names_itself_in_its_diagnostic () =
  let assignment =
    load_error_of_runtime_toml
      ~what:"an assignment to an unknown runtime"
      (routing_reference_base ^ "\n[runtime.assignments]\nkeeper_a = \"local.typo\"\n")
  in
  check bool "assignment diagnostic names the keeper's table entry" true
    (String_util.contains_substring assignment "[runtime.assignments].keeper_a = \"local.typo\"");
  let media =
    load_error_of_runtime_toml
      ~what:"a [runtime.media].vision_reader naming an unknown runtime"
      (routing_reference_base ^ "\n[runtime.media]\nvision_reader = \"local.typo\"\n")
  in
  check bool "media override diagnostic names the field" true
    (String_util.contains_substring media "[runtime.media].vision_reader = \"local.typo\"")

let test_routing_reference_domains_stay_distinct () =
  let order =
    "\n[runtime.orders.safe]\nsteps = [{ service = \"local\", model = \"good\" }]\n" in
  with_temp_runtime_toml
    (routing_reference_base ^ order ^ "\n[runtime.assignments]\nkeeper_a = \"safe\"\n")
    (fun path ->
       match load_list_text ~config_path:path with
       | Error msg -> failf "an assignment naming an order must load: %s" msg
       | Ok (_runtimes, _default, assignments, _media, _lanes) ->
         check (option string) "assignment keeps its order target" (Some "safe")
           (List.assoc_opt "keeper_a" assignments));
  let media =
    load_error_of_runtime_toml
      ~what:"a [runtime.media].vision_reader naming an order"
      (routing_reference_base ^ order ^ "\n[runtime.media]\nvision_reader = \"safe\"\n")
  in
  check bool "media override refuses an order's name" true
    (String_util.contains_substring media "[runtime.media].vision_reader = \"safe\"")

let test_strict_init_rejects_assigned_runtime_absent_from_agent_core_catalog () =
  let catalog =
    "[[models]]\n\
     model_id = \"chat\"\n\
     base = \"ollama\"\n\
     max_context_tokens = 1024\n"
  in
  let runtime_toml =
    "[providers.ollama]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [models.good]\n\
     api-name = \"chat\"\n\
     max-context = 1024\n\
     \n\
     [models.missing]\n\
     api-name = \"missing-from-agent_core-catalog\"\n\
     max-context = 1024\n\
     \n\
     [ollama.good]\n\
     \n\
     [ollama.missing]\n\
     \n\
     [runtime]\n\
     default = \"ollama.good\"\n\
     \n\
     [runtime.assignments]\n\
     keeper_a = \"ollama.missing\"\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default_strict ~config_path:path with
         | Ok () ->
           failf "strict runtime init should reject assigned uncatalogued runtime"
         | Error msg ->
           check bool "error mentions AGENT_CORE catalog gate" true
             (String_util.contains_substring msg "absent from the AGENT_CORE capability catalog");
           check bool "error mentions assigned runtime id" true
             (String_util.contains_substring msg "ollama.missing")))

let test_runtime_capability_gate_reports_missing_catalog_models () =
  let catalog =
    "[[models]]\n\
     model_id = \"other-family\"\n\
     base = \"openai_chat\"\n\
     max_context_tokens = 1024\n"
  in
  let runtime_toml =
    "[providers.custom]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://custom.example/v1\"\n\
     \n\
     [models.sample]\n\
     api-name = \"missing-family-123\"\n\
     max-context = 2048\n\
     \n\
     [custom.sample]\n\
     \n\
     [runtime]\n\
     default = \"custom.sample\"\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml @@ fun path ->
       match Runtime.init_default_strict_report ~config_path:path with
       | Ok () -> fail "missing provider-qualified catalog row should fail strict init"
       | Error (Runtime.Runtime_config_error msg) ->
         failf "expected missing catalog report, got config error: %s" msg
       | Error (Runtime.Missing_catalog_models report) ->
         check int "one missing runtime" 1 (List.length report.missing_models);
         let missing = List.hd report.missing_models in
         check string "runtime id" "custom.sample" missing.runtime_id;
         check string "provider id" "custom" missing.provider_id;
         (* The label is the declared [providers.custom] table name, not the
            wire kind: the adapter stamps [Provider_config.provider_id], so the
            missing-row diagnostic tells the operator which catalog
            [provider_name] to add instead of the generic "openai_compat". *)
         check string "provider label" "custom" missing.provider_label;
         check string "model id" "missing-family-123" missing.model_id;
         check bool "diagnostic names where a row is written" true
           (String_util.contains_substring
              (Runtime.strict_init_error_to_string
                 (Runtime.Missing_catalog_models report))
              "AGENT_CORE embedded catalog");
         check bool "diagnostic reports provider label" true
           (String_util.contains_substring
              (Runtime.strict_init_error_to_string
                 (Runtime.Missing_catalog_models report))
              "provider_label=custom");
         match Runtime.init_default_degraded_report ~config_path:path with
         | Error (Runtime.Runtime_config_error msg) ->
           check bool "a degraded boot has no runtime left to run" true
             (String_util.contains_substring msg "all configured runtime models are absent")
         | Error (Runtime.Missing_catalog_models _) | Ok _ ->
           fail "a degraded boot came up with no model the catalog knows")

let test_degraded_assignment_isolation_preserves_routing_and_recovers () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let server = Exact_output_fixture.start_server
      ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply
         (Exact_output_fixture.openai_response (`Assoc ["answer", `String "route reached"]))) in
  let catalog_row id = Printf.sprintf
    "[[models]]\nmodel_id = %S\nprovider_name = \"fixture\"\nbase = \"openai_chat\"\nmax_context_tokens = 8192\nmax_output_tokens = 1024\nsupports_tools = true\nsupports_native_streaming = false\n" id in
  let catalog = catalog_row "good" in
  let runtime_toml = Printf.sprintf {|[runtime]
default = "fixture.good"
[runtime.assignments]
affected = "fixture.missing"
healthy = "fixture.good"
[providers.fixture]
protocol = "openai-compatible-http"
endpoint = %S
[models.good]
api-name = "good"
max-context = 8192
temperature = 0.25
streaming = false
[models.missing]
api-name = "missing"
max-context = 8192
streaming = false
[fixture.good]
[fixture.missing]
|} server.base_url in
  let snapshot = Runtime.For_testing.snapshot () in
  let base_path = Masc_test_deps.setup_test_workspace () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot; Masc_test_deps.cleanup_test_workspace base_path)
    (fun () -> with_model_catalog_content catalog @@ fun () ->
      with_temp_runtime_toml runtime_toml @@ fun path ->
      let init () = match Runtime.init_default_degraded_report ~config_path:path with
        | Ok outcome -> outcome
        | Error error -> fail (Runtime.strict_init_error_to_string error) in
      (match init () with
       | Runtime.Initialized -> fail "missing catalog row must remain observable"
       | Runtime.Initialized_degraded report ->
           check (list string) "only affected assignment unavailable" ["affected"]
             (List.map (fun (a : Runtime.unavailable_runtime_assignment) -> a.keeper_name) report.unavailable_assignments));
      check (option string) "configured assignment is retained" (Some "fixture.missing")
        (Runtime.runtime_id_for_keeper "affected");
      check string "default identity is unchanged" "fixture.good" (Runtime.get_default_runtime_id ());
      let meta keeper = match Masc_test_deps.meta_of_json_fixture
          (`Assoc ["name", `String keeper; "trace_id", `String ("trace-" ^ keeper)]) with
        | Ok meta -> meta | Error detail -> fail detail in
      let assert_unavailable = function
        | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; detail })) ->
            check string "runtime configuration error" "runtime_id" field;
            check bool "exact configured identity in reason" true
              (String_util.contains_substring detail "fixture.missing")
        | Error error -> fail (Agent_core.Error.to_string error)
        | Ok _ -> fail "unavailable assignment dispatched" in
      let run keeper =
        let meta = meta keeper in
        Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper }) ~raw_trace:None ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk ~runtime_id:(Keeper_meta_contract.runtime_id_of_meta meta)
          ~keeper_name:keeper ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path) ~system_prompt:"Answer the fixture task."
          ~goal:"Return the fixture answer." ~agent_core_tools:[] ~sw ~net:env#net () in
      let assignment_projection keeper =
        let projection = Server_dashboard_runtime_resolved_json.build
            ~generated_at_iso:"2026-09-07T00:00:00Z"
            ~config:(Workspace.default_config base_path) in
        Yojson.Safe.Util.(projection |> member "assignments" |> to_list)
        |> List.find (fun row ->
          Yojson.Safe.Util.(row |> member "keeper" |> to_string) = keeper) in
      (match Runtime.resolve_assignment "fixture.missing" with
       | `Unavailable missing -> check string "catalog identity is typed" "missing" missing.model_id
       | `Missing | `Lane _ -> fail "configured unavailable runtime became unknown or active");
      let projection = assignment_projection "affected" in
      check string "Dashboard exposes the unavailable state" "unavailable"
        Yojson.Safe.Util.(projection |> member "resolved" |> member "kind" |> to_string);
      check string "Dashboard preserves the requested ID" "fixture.missing"
        Yojson.Safe.Util.(projection |> member "resolved" |> member "id" |> to_string);
      let affected_meta = meta "affected" in
      assert_unavailable (Keeper_unified_turn_pre_dispatch.build_runtime_execution
          ~meta:affected_meta ~runtime_id:(Keeper_meta_contract.runtime_id_of_meta affected_meta)
          ~deferred_runtime_lane:None);
      assert_unavailable (run "affected");
      check int "no provider request for unavailable assignment" 0 (Exact_output_fixture.post_count server);
      (match Runtime.edit_config_text ~runtime_config_path:path
          (fun source -> source ^ "\n[tui]\ntheme = \"gruvbox-dark\"\n") with
       | Ok _ -> () | Error detail -> fail detail);
      check (option string) "unrelated config save retains exact assignment" (Some "fixture.missing")
        (Runtime.runtime_id_for_keeper "affected");
      (match Runtime.resolve_assignment "fixture.missing" with
       | `Unavailable _ -> () | `Missing | `Lane _ -> fail "config save reactivated unavailable assignment");
      assert_unavailable (run "affected");
      check int "unrelated save cannot permit a provider request" 0 (Exact_output_fixture.post_count server);
      List.iter (fun keeper -> match run keeper with
        | Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error)) ["healthy"; "default-rider"];
      check int "healthy and default Keeper both reach the real HTTP provider" 2
        (Exact_output_fixture.post_count server);
      (with_model_catalog_content (catalog ^ catalog_row "missing") @@ fun () ->
      (match init () with Runtime.Initialized -> () | Runtime.Initialized_degraded _ -> fail "restored row stayed unavailable");
      check (option string) "recovery did not rewrite the assignment" (Some "fixture.missing")
        (Runtime.runtime_id_for_keeper "affected");
      (match run "affected" with Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error));
      check int "same assigned Keeper now reaches provider" 3 (Exact_output_fixture.post_count server);
      let body = List.nth (Exact_output_fixture.request_bodies server) 2 |> Yojson.Safe.from_string in
      check string "restored route used its own model, not default" "missing"
        Yojson.Safe.Util.(body |> member "model" |> to_string));
      (* Prove restoration before changing this assignment into a declared lane. *)
      with_model_catalog_content catalog @@ fun () ->
      let shadowed_lane_toml = runtime_toml ^
        "\n[runtime.lanes.\"fixture.missing\"]\ncandidates = [\"fixture.good\"]\n" in
      (with_temp_runtime_toml shadowed_lane_toml @@ fun shadow_path ->
        (match Runtime.init_default_degraded_report ~config_path:shadow_path with
         | Ok (Runtime.Initialized_degraded report) ->
             check (list string) "healthy declared lane is not an unavailable assignment" []
               (List.map (fun (a : Runtime.unavailable_runtime_assignment) -> a.keeper_name)
                  report.unavailable_assignments)
         | Ok Runtime.Initialized -> fail "shadowed missing binding still needs a catalog report"
         | Error error -> fail (Runtime.strict_init_error_to_string error));
        (match Keeper_unified_turn_pre_dispatch.build_runtime_execution
            ~meta:affected_meta ~runtime_id:"fixture.missing" ~deferred_runtime_lane:None with
         | Ok execution ->
             check string "pre-dispatch keeps the requested lane ID" "fixture.missing"
               execution.runtime_id;
             check (float 0.000001) "pre-dispatch uses the lane candidate temperature" 0.25
               execution.temperature
         | Error error -> fail (Agent_core.Error.to_string error));
        let projection = assignment_projection "affected" in
        check string "Dashboard resolves the healthy shadowing lane" "lane"
          Yojson.Safe.Util.(projection |> member "resolved" |> member "kind" |> to_string);
        (match run "affected" with Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error));
        check int "healthy lane reaches the actual HTTP provider" 4
          (Exact_output_fixture.post_count server);
        let body = List.nth (Exact_output_fixture.request_bodies server) 3 |> Yojson.Safe.from_string in
        check string "declared lane serves its healthy candidate" "good"
          Yojson.Safe.Util.(body |> member "model" |> to_string);
        check (float 0.000001) "actual provider sees the candidate temperature" 0.25
          Yojson.Safe.Util.(body |> member "temperature" |> to_float)))

(* task-1649: a lane whose every candidate is missing from the catalog is
   dropped whole at load, and any routing reference to a missing runtime --
   default, media failover, lane candidate or whole lane -- refuses the
   degraded boot in [degrade_loaded_for_missing_catalog] (runtime.ml)
   ([Runtime_config_error]); [server_runtime_bootstrap.ml] answers that by
   entering [Setup_required]. The hot-reload save path
   ([Runtime.save_config_text] / [validate_config_text]) rejects the same
   config for the same reason. A partially-dropped lane is pinned by
   `test_server_degraded_init_rejects_uncatalogued_lane_and_media_routes`;
   this pins that a *fully*-dropped lane also refuses to boot and the refusal
   names the lane under "[runtime.lanes].dropped.<lane>", not just
   "[runtime.lanes].candidates.<lane>". *)
let test_fully_dropped_lane_refuses_degraded_boot_and_names_the_lane () =
  let catalog =
    "[[models]]\n\
     model_id = \"good\"\n\
     provider_name = \"fixture\"\n\
     base = \"openai_chat\"\n\
     max_context_tokens = 8192\n\
     max_output_tokens = 1024\n\
     supports_tools = true\n\
     supports_native_streaming = false\n" in
  let runtime_toml = {|[runtime]
default = "fixture.good"
[runtime.assignments]
affected = "orphaned-lane"
[runtime.lanes.orphaned-lane]
candidates = [ "fixture.missing-one", "fixture.missing-two" ]
[providers.fixture]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
[models.good]
api-name = "good"
max-context = 8192
streaming = false
[models.missing-one]
api-name = "missing-one"
max-context = 8192
streaming = false
[models.missing-two]
api-name = "missing-two"
max-context = 8192
streaming = false
[fixture.good]
[fixture.missing-one]
[fixture.missing-two]
|} in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () -> with_model_catalog_content catalog @@ fun () ->
      with_temp_runtime_toml runtime_toml @@ fun path ->
      match Runtime.init_default_degraded_report ~config_path:path with
      | Ok Runtime.Initialized ->
        fail "a lane with every candidate missing must not boot as fully catalog-known"
      | Ok (Runtime.Initialized_degraded _) ->
        fail "a fully-dropped lane must refuse degraded boot, not silently continue with it gone"
      | Error (Runtime.Missing_catalog_models report) ->
        failf
          "expected a routing-reference config error, got a bare missing-catalog report: %s"
          (Runtime.strict_init_error_to_string (Runtime.Missing_catalog_models report))
      | Error (Runtime.Runtime_config_error msg) ->
        check bool "diagnostic names the fully-dropped lane, not just its candidates" true
          (String_util.contains_substring msg "[runtime.lanes].dropped.orphaned-lane");
        check bool "diagnostic lists both missing candidates" true
          (String_util.contains_substring msg "fixture.missing-one"
           && String_util.contains_substring msg "fixture.missing-two");
        check bool "diagnostic still refuses to erase the assignment into the default" true
          (String_util.contains_substring msg "default fallback"))

let test_server_degraded_init_rejects_uncatalogued_lane_and_media_routes () =
  let catalog =
    "[[models]]\n\
     model_id = \"good\"\n\
     provider_name = \"ollama\"\n\
     base = \"ollama\"\n\
     max_context_tokens = 1024\n"
  in
  let runtime_toml =
    "[providers.ollama]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [models.good]\n\
     api-name = \"good\"\n\
     max-context = 1024\n\
     \n\
     [models.missing]\n\
     api-name = \"missing-from-agent_core-catalog\"\n\
     max-context = 1024\n\
     \n\
     [ollama.good]\n\
     \n\
     [ollama.missing]\n\
     \n\
     [runtime]\n\
     default = \"ollama.good\"\n\
     \n\
     [runtime.media]\n\
     vision_reader = \"ollama.missing\"\n\
     \n\
     [runtime.assignments]\n\
     keeper_a = \"ollama.missing\"\n\
     keeper_b = \"ollama.good\"\n\
     \n\
     [runtime.lanes.safe]\n\
     candidates = [\"ollama.missing\", \"ollama.good\"]\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml @@ fun path ->
       match Runtime.init_default_degraded_report ~config_path:path with
       | Ok Runtime.Initialized -> fail "expected referenced missing runtime to fail"
       | Ok (Runtime.Initialized_degraded _) ->
         fail "referenced missing runtime must not degrade into fallback routing"
       | Error (Runtime.Missing_catalog_models report) ->
         failf
           "expected routing-reference config error, got missing catalog report: %s"
           (Runtime.strict_init_error_to_string (Runtime.Missing_catalog_models report))
       | Error (Runtime.Runtime_config_error msg) ->
         check bool "diagnostic names keeper assignment" true
           (String_util.contains_substring msg "[runtime.assignments].keeper_a");
         check bool "diagnostic names media override" true
           (String_util.contains_substring msg "[runtime.media].vision_reader");
         check bool "diagnostic names lane candidates" true
           (String_util.contains_substring msg "[runtime.lanes].candidates.safe");
         check bool "diagnostic rejects fallback erasure" true
           (String_util.contains_substring msg "default fallback"))

let test_server_degraded_init_disables_unreferenced_uncatalogued_runtimes () =
  let catalog =
    "[[models]]\n\
     model_id = \"good\"\n\
     provider_name = \"ollama\"\n\
     base = \"ollama\"\n\
     max_context_tokens = 1024\n"
  in
  (* [models.missing] intentionally has no max-context override. Degraded
     startup must remove its missing catalog binding before validating the
     surviving runtimes' effective context windows. *)
  let runtime_toml =
    "[providers.ollama]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [models.good]\n\
     api-name = \"good\"\n\
     max-context = 1024\n\
     \n\
     [models.missing]\n\
     api-name = \"missing-from-agent_core-catalog\"\n\
     \n\
     [ollama.good]\n\
     \n\
     [ollama.missing]\n\
     \n\
     [runtime]\n\
     default = \"ollama.good\"\n\
     \n\
     [runtime.media]\n\
     vision_reader = \"ollama.good\"\n\
     \n\
     [runtime.assignments]\n\
     keeper_b = \"ollama.good\"\n\
     \n\
     [runtime.lanes.safe]\n\
     candidates = [\"ollama.good\"]\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml @@ fun path ->
       match Runtime.init_default_degraded_report ~config_path:path with
       | Error err ->
         failf
           "server degraded init should disable only unreferenced catalog gaps: %s"
           (Runtime.strict_init_error_to_string err)
       | Ok Runtime.Initialized -> fail "expected degraded startup outcome"
       | Ok (Runtime.Initialized_degraded degradation) ->
         check string "configured default"
           "ollama.good"
           degradation.configured_default_runtime_id;
         check (list string) "active runtime ids"
           [ "ollama.good" ]
           (Runtime.get_runtime_ids ());
         check (list string) "no unavailable assignment"
           []
           (List.map
              (fun (entry : Runtime.unavailable_runtime_assignment) -> entry.keeper_name)
              degradation.unavailable_assignments);
         check (option string) "catalog-known assignment preserved"
           (Some "ollama.good")
           (Runtime.runtime_id_for_keeper "keeper_b");
         check (option string) "media override keeps known vision_reader"
           (Some "ollama.good")
           (Runtime.media_overrides ()).vision_reader;
         (match
            List.find_opt
              (fun (lane : Runtime_lane.t) -> String.equal lane.id "safe")
              (Runtime.lanes ())
          with
          | None -> fail "lane should remain with its known candidate"
          | Some lane ->
            check (list string) "lane candidates keep known ids only"
              [ "ollama.good" ]
              (Runtime_lane.ordered_candidates lane));
         check bool "runtime records startup degradation" true
           (Runtime.startup_degraded ());
         let json =
           Runtime.startup_degradation_to_yojson
         ~exact_slots:(Runtime.exact_slot_degradation ())
         ~exact_registry_stale:(Runtime.exact_output_registry_stale ())
         (Runtime.startup_degradation ())
         in
         let rendered = Yojson.Safe.to_string json in
         check bool "json is operator-visible degraded" true
           (String_util.contains_substring rendered "\"status\":\"degraded\"");
         check bool "json names disabled runtime" true
           (String_util.contains_substring rendered "ollama.missing"))

let test_server_degraded_init_preserves_lane_order () =
  let lane_order_testable =
    Alcotest.testable Runtime_lane.pp_order Runtime_lane.equal_order
  in
  let catalog =
    "[[models]]\n\
     model_id = \"good\"\n\
     provider_name = \"ollama\"\n\
     base = \"ollama\"\n\
     max_context_tokens = 1024\n"
  in
  let runtime_toml =
    "[providers.ollama]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [models.good]\n\
     api-name = \"good\"\n\
     max-context = 1024\n\
     \n\
     [models.missing]\n\
     api-name = \"missing-from-agent_core-catalog\"\n\
     \n\
     [ollama.good]\n\
     \n\
     [ollama.missing]\n\
     \n\
     [runtime]\n\
     default = \"ollama.good\"\n\
     \n\
     [runtime.lanes.spread_safe]\n\
     order = \"spread_by_keeper\"\n\
     candidates = [\"ollama.good\"]\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml @@ fun path ->
       match Runtime.init_default_degraded_report ~config_path:path with
       | Error err ->
         failf "degraded init should preserve valid spread lane: %s"
           (Runtime.strict_init_error_to_string err)
       | Ok Runtime.Initialized -> fail "expected degraded startup outcome"
       | Ok (Runtime.Initialized_degraded _) ->
         (match
            List.find_opt
              (fun (lane : Runtime_lane.t) -> String.equal lane.id "spread_safe")
              (Runtime.lanes ())
          with
          | None -> fail "spread_safe lane should survive degraded startup"
          | Some lane ->
            check lane_order_testable "degraded startup preserves lane order"
              Runtime_lane.Spread_by_keeper
              (Runtime_lane.order lane)))

let test_server_degraded_init_rejects_uncatalogued_default () =
  let catalog =
    "[[models]]\n\
     model_id = \"good\"\n\
     provider_name = \"ollama\"\n\
     base = \"ollama\"\n\
     max_context_tokens = 1024\n"
  in
  let runtime_toml =
    "[providers.ollama]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [models.good]\n\
     api-name = \"good\"\n\
     max-context = 1024\n\
     \n\
     [models.missing]\n\
     api-name = \"missing-from-agent_core-catalog\"\n\
     max-context = 1024\n\
     \n\
     [ollama.good]\n\
     \n\
     [ollama.missing]\n\
     \n\
     [runtime]\n\
     default = \"ollama.missing\"\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml @@ fun path ->
       match Runtime.init_default_degraded_report ~config_path:path with
       | Ok Runtime.Initialized -> fail "expected missing default catalog row"
       | Ok (Runtime.Initialized_degraded _) ->
         fail "a missing configured default must refuse the boot, not pick another default"
       | Error (Runtime.Missing_catalog_models report) ->
         failf
           "expected default-specific config error, got missing catalog report: %s"
           (Runtime.strict_init_error_to_string
              (Runtime.Missing_catalog_models report))
       | Error (Runtime.Runtime_config_error msg) ->
         check bool "error names runtime default" true
           (String_util.contains_substring msg "[runtime].default");
         check bool "error names missing default runtime" true
           (String_util.contains_substring msg "ollama.missing");
         check bool "error rejects alternate default routing" true
           (String_util.contains_substring msg "default fallback");
         check bool "error says the configured default stays" true
           (String_util.contains_substring msg "will not select a different default runtime"))

let test_runtime_toml_max_concurrent_flows_to_provider_config () =
  with_fake_runtime_model_catalog @@ fun () ->
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [providers.limited]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     max-concurrent = 5\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"no-cap\" }]\n\
     \n\
     [runtime.orders.capped]\n\
     steps = [{ service = \"limited\", model = \"capped\" }]\n\
     \n\
     [runtime.services.local.models.no-cap]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.services.limited.models.capped]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  with_temp_runtime_toml content (fun path ->
    match load_list_text ~config_path:path with
    | Error msg -> failf "runtime TOML should materialize: %s" msg
    | Ok
        ( runtimes
        , _default
        , _assignments
        , _media_failover
        , _lanes ) ->
      let expect id expected =
        match
          List.find_opt (fun (rt : Runtime_instance.t) -> String.equal rt.id id) runtimes
        with
        | None -> failf "expected runtime %s" id
        | Some rt ->
          check
            (option int)
            (Printf.sprintf "%s binding max_concurrent" id)
            expected
            rt.Runtime_instance.binding.max_concurrent;
          check
            (option int)
            (Printf.sprintf "%s provider_config max_concurrent_requests" id)
            expected
            (agent_core_provider_config rt).max_concurrent_requests;
          let selected_provider_config = agent_core_provider_config rt in
          check
            (option int)
            (Printf.sprintf "%s selected provider config admission" id)
            expected
            selected_provider_config.max_concurrent_requests
      in
      expect "local.no-cap" None;
      expect "limited.capped" (Some 5))

(* Under the Reasoning_effort dialect the wire field comes from the declared
   effort, not from enable_thinking, so the effort a step names has to reach
   the materialized provider config. It did not: only the official-client path
   read it, which left an HTTP model whose endpoint honours the control
   reasoning as it liked on every turn with no way to say otherwise. *)
let test_runtime_toml_reasoning_effort_flows_to_provider_config () =
  with_fake_runtime_model_catalog @@ fun () ->
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"undeclared\" }]\n\
     \n\
     [runtime.orders.quiet]\n\
     steps = [{ service = \"local\", model = \"quiet\", effort = \"low\" }]\n\
     \n\
     [runtime.services.local.models.undeclared]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.services.local.models.quiet]\n\
     max-context = 1024\n\
     tools-support = false\n\
     thinking-support = true\n\
     \n\
     [runtime.services.local.models.quiet.capabilities]\n\
     thinking-control-format = \"reasoning-effort\"\n\
     accepted-reasoning-efforts = [\"low\", \"high\"]\n"
  in
  with_temp_runtime_toml content (fun path ->
    match load_list_text ~config_path:path with
    | Error msg -> failf "runtime TOML should materialize: %s" msg
    | Ok (runtimes, _default, _assignments, _media_failover, _lanes) ->
      let effort id =
        match
          List.find_opt (fun (rt : Runtime_instance.t) -> String.equal rt.id id) runtimes
        with
        | None -> failf "expected runtime %s" id
        | Some rt ->
          Option.map
            Llm_provider.Reasoning_effort.to_string
            (agent_core_provider_config rt).reasoning_effort
      in
      check (option string) "declared effort reaches the provider config"
        (Some "low") (effort "local.quiet-low");
      check (option string) "omitted effort stays absent" None
        (effort "local.undeclared"))

(* The old tables state the effort on the model's row. *)
let test_a_model_row_effort_flows_to_provider_config () =
  with_fake_runtime_model_catalog @@ fun () ->
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [models.undeclared]\n\
     api-name = \"undeclared\"\n\
     max-context = 1024\n\
     \n\
     [models.quiet]\n\
     api-name = \"quiet\"\n\
     max-context = 1024\n\
     reasoning-effort = \"none\"\n\
     \n\
     [local.undeclared]\n\
     \n\
     [local.quiet]\n\
     \n\
     [runtime]\n\
     default = \"local.undeclared\"\n"
  in
  with_temp_runtime_toml content (fun path ->
    match load_list_text ~config_path:path with
    | Error msg -> failf "runtime TOML should materialize: %s" msg
    | Ok (runtimes, _default, _assignments, _media_failover, _lanes) ->
      let effort id =
        match
          List.find_opt (fun (rt : Runtime_instance.t) -> String.equal rt.id id) runtimes
        with
        | None -> failf "expected runtime %s" id
        | Some rt ->
          Option.map
            Llm_provider.Reasoning_effort.to_string
            (agent_core_provider_config rt).reasoning_effort
      in
      check (option string) "declared effort reaches the provider config"
        (Some "none") (effort "local.quiet");
      check (option string) "omitted effort stays absent" None
        (effort "local.undeclared"))

let test_load_allows_a_lane_that_mixes_checkpoint_owners () =
  with_fake_runtime_model_catalog @@ fun () ->
  with_temp_runtime_toml
    "[providers.local]\n\
     display-name = \"Local\"\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://localhost:11434\"\n\
     \n\
     [providers.subscription]\n\
     display-name = \"Claude Code Subscription\"\n\
     protocol = \"claude-code\"\n\
     command = \"/usr/bin/true\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"chat\" }]\n\
     \n\
     [runtime.orders.\"subscription.sonnet\"]\n\
     steps = [\n\
     \  { service = \"claude-code\", model = \"sonnet\" },\n\
     \  { service = \"local\", model = \"chat\" },\n\
     ]\n\
     \n\
     [runtime.services.local.models.chat]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.services.claude-code.models.sonnet]\n\
     max-context = 200000\n"
    (fun path ->
      match load_list_text ~config_path:path with
      | Ok _ -> ()
      | Error msg -> failf "a mixed-owner failover order must load: %s" msg)

let test_structured_judge_runtime_key_is_rejected () =
  match
    Runtime_toml.parse_string
      "[runtime]\ndefault = \"local.chat\"\nstructured_judge = \"local.judge\"\n"
  with
  | Ok _ -> fail "[runtime].structured_judge must be rejected as an unknown key"
  | Error errors ->
    check bool "removed key is named in the parse error" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String.equal error.path "runtime.structured_judge"
            && String_util.contains_substring error.message "unknown [runtime] key")
         errors)

let test_save_config_text_commits_exact_registry_with_runtime_state () =
  Masc_test_deps.with_process_env "OPENAI_API_KEY" (Some "synthetic-no-network") @@ fun () ->
  (* A commit rebuilds the registry from the bindings of the text it writes.
     This one only has to be published first, so that a commit replaces it. *)
  let targets : Exact_output_fixture.target_fixture list =
    [ { id = "slot-a"; base_url = "http://127.0.0.1:9" } ]
  in
  ignore
    (Exact_output_fixture.publish_registry
       ~lane_id:"librarian_exact"
       ~slot_ids:[ "slot-a" ]
       (Exact_output_fixture.resolver_snapshot
          ~source:"runtime raw-save exact replacement"
          targets)
      : Runtime_exact_output_registry.t);
  let chat = "openai-responses.gpt-5.6-luna" and libr = "openai-responses.gpt-5.6-sol" in
  (* [unlisted.model] runs on a provider the model catalog has no row for, so
     the registry leaves its slot out. *)
  let content ~default slot =
    Printf.sprintf
      "[providers.openai-responses]\n\
       protocol = \"openai-compatible-http\"\n\
       endpoint = \"https://api.openai.com\"\n\
       exact-body-timeout-s = 120.0\n\
       \n\
       [providers.openai-responses.credentials]\n\
       type = \"env\"\n\
       key = \"OPENAI_API_KEY\"\n\
       \n\
       [providers.unlisted]\n\
       protocol = \"openai-compatible-http\"\n\
       endpoint = \"http://127.0.0.1:9/v1\"\n\
       exact-body-timeout-s = 120.0\n\
       \n\
       [runtime]\n\
       default = \"%s\"\n\
       \n\
       [runtime.orders.chat]\n\
       steps = [{ service = \"openai-responses\", model = \"gpt-5.6-luna\" }]\n\
       \n\
       [runtime.orders.libr]\n\
       steps = [{ service = \"openai-responses\", model = \"gpt-5.6-sol\" }]\n\
       \n\
       [runtime.orders.unlisted]\n\
       steps = [{ service = \"unlisted\", model = \"model\" }]\n\
       \n\
       [runtime.services.unlisted.models.model]\n\
       max-context = 8192\n\
       tools-support = false\n\
       \n\
       [runtime.services.unlisted.models.model.capabilities]\n\
       supports-response-format-json = true\n\
       \n\
       [runtime.exact_output_lanes.librarian_exact]\n\
       slots = [\"%s\"]\n\
       max_output_tokens = 4096\n"
      default
      slot
  in
  let registry_exn () =
    match Runtime_exact_output_registry.current () with
    | Ok registry -> registry
    | Error error ->
      failf
        "exact-output registry must be published: %s"
        (Runtime_exact_output_registry.publication_error_to_string error)
  in
  let slots_exn ~lane_id registry =
    match
      Runtime_exact_output_registry.resolve_lane registry ~lane_id
    with
    | Ok resolved -> List.map Runtime_exact_output_registry.lane_slot_id resolved.slots
    | Error error ->
      failf
        "exact-output lane %S must exist: %s"
        lane_id
         (Runtime_exact_output_registry.lane_resolution_error_to_string error)
  in
  let lane_is_unconfigured ~lane_id registry =
    match Runtime_exact_output_registry.resolve_lane registry ~lane_id with
    | Error
        (Runtime_exact_output_registry.Exact_lane_unconfigured
           { lane_id = actual_lane_id }) ->
      String.equal lane_id actual_lane_id
    | Error _ | Ok _ -> false
  in
  let lane_has_no_admitted_slots ~lane_id registry =
    match Runtime_exact_output_registry.resolve_lane registry ~lane_id with
    | Error
        (Runtime_exact_output_registry.No_admitted_lane_slots
           { lane_id = actual_lane_id }) ->
      String.equal lane_id actual_lane_id
    | Error _ | Ok _ -> false
  in
  let baseline = content ~default:"chat" chat in
  with_temp_runtime_toml baseline (fun path ->
    (match Runtime.save_config_text ~runtime_config_path:path baseline with
     | Error detail -> failf "baseline exact save failed: %s" detail
     | Ok _receipt -> ());
    let stable_registry = registry_exn () in
    let degraded = content ~default:"libr" "unlisted.model" in
    (match Runtime.save_config_text ~runtime_config_path:path degraded with
     | Error detail ->
       failf "optional unbound exact target must not reject raw save: %s" detail
     | Ok _receipt -> ());
    check string "degraded save commits file" degraded (Fs_compat.load_file path);
    check string "degraded save commits runtime cache" libr
      (Runtime.get_default_runtime_id ());
    let after_degraded = registry_exn () in
    check bool "degraded save republishes the registry" true
      (not (after_degraded == stable_registry));
    check bool "degraded save leaves optional lane without admitted slots" true
      (lane_has_no_admitted_slots
         ~lane_id:"librarian_exact"
         after_degraded);
    check bool "degraded save does not synthesize HITL lane" true
      (lane_is_unconfigured ~lane_id:"hitl_auto_judge" after_degraded);
    let replacement = content ~default:"chat" libr in
    let original_revision =
      Runtime.config_source_revision_to_string
        (Runtime.config_observation ~path baseline).source_revision
    in
    let current_observation = Runtime.config_observation ~path degraded in
    let stale_state = Runtime.exact_output_registry_stale () in
    (match Runtime.save_config_text_if_current ~runtime_config_path:path ~expected_source_path:path
             ~expected_source_revision:original_revision replacement with
     | Error (Runtime.Config_source_conflict current) ->
       check string "conflict carries current path" path current.path;
       check string "conflict carries intervening source" degraded current.source_text;
       check string "conflict revision identifies intervening source"
         (Runtime.config_source_revision_to_string current_observation.source_revision)
         (Runtime.config_source_revision_to_string current.source_revision)
     | Error (Runtime.Config_edit_failed detail) -> failf "expected source conflict: %s" detail
     | Ok _ -> fail "a stale editor must not overwrite the intervening commit");
    check string "source conflict preserves file" degraded (Fs_compat.load_file path);
    check string "source conflict preserves runtime cache" libr
      (Runtime.get_default_runtime_id ());
    check bool "source conflict preserves registry identity" true
      (registry_exn () == after_degraded);
    check bool "source conflict preserves registry staleness" true
      (Runtime.exact_output_registry_stale () = stale_state);
    (match Runtime.save_config_text_if_current ~runtime_config_path:path ~expected_source_path:path
             ~expected_source_revision:"invalid" replacement with
     | Error (Runtime.Config_edit_failed _) -> ()
     | Error (Runtime.Config_source_conflict _) | Ok _ ->
       fail "a malformed revision must fail admission");
    check string "malformed revision preserves file" degraded (Fs_compat.load_file path);
    check bool "malformed revision preserves registry" true
      (registry_exn () == after_degraded);
    let failed_path = path ^ ".directory" in
    Unix.mkdir failed_path 0o755;
    Fun.protect
      ~finally:(fun () -> Unix.rmdir failed_path)
      (fun () ->
         (match Runtime.save_config_text ~runtime_config_path:failed_path replacement with
          | Ok _receipt -> fail "directory target must reject atomic runtime save"
          | Error detail ->
            check bool "write failure is surfaced" true
              (String_util.contains_substring detail "save_file_atomic"));
         check string "write failure preserves runtime cache" libr
           (Runtime.get_default_runtime_id ());
         let after_write_failure = registry_exn () in
         check bool "write failure preserves the published registry" true
           (after_write_failure == after_degraded);
         check bool "write failure preserves no-admitted lane" true
           (lane_has_no_admitted_slots
              ~lane_id:"librarian_exact"
              after_write_failure);
         check bool "write failure does not synthesize HITL lane" true
           (lane_is_unconfigured
              ~lane_id:"hitl_auto_judge"
              after_write_failure));
    (match Runtime.save_config_text_if_current ~runtime_config_path:path ~expected_source_path:path
             ~expected_source_revision:
               (Runtime.config_source_revision_to_string current_observation.source_revision)
             replacement with
     | Error (Runtime.Config_edit_failed detail) -> failf "valid exact replacement failed: %s" detail
     | Error (Runtime.Config_source_conflict _) -> fail "fresh revision must commit"
     | Ok _receipt -> ());
    check string "valid save commits file" replacement (Fs_compat.load_file path);
    check string "valid save commits runtime cache" chat
      (Runtime.get_default_runtime_id ());
    let replaced = registry_exn () in
    check bool "valid save republishes the registry" true
      (not (replaced == after_degraded));
    check (list string) "valid save commits registry slots" [ libr ]
      (slots_exn ~lane_id:"librarian_exact" replaced);
    check bool "valid save does not synthesize HITL lane" true
      (lane_is_unconfigured ~lane_id:"hitl_auto_judge" replaced))

let test_unknown_capability_key_rejected_at_load () =
  let content =
    "[providers.capcheck]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [providers.capcheck.capabilities]\n\
     supports-teleport = true\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"capcheck\", model = \"sample\" }]\n\
     \n\
     [runtime.services.capcheck.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Ok _ -> fail "an unknown capabilities key must be rejected at load"
  | Error errors ->
    check
      bool
      "the rejection names the offending key path"
      true
      (List.exists
         (fun (e : Runtime_toml.parse_error) ->
            String.equal
              e.path
              "providers.capcheck.capabilities.supports-teleport")
         errors)

let test_model_capability_keys_checked_at_load () =
  let config capabilities =
    Printf.sprintf
      {|[providers.capcheck]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"

[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "capcheck", model = "sample" }]

[runtime.services.capcheck.models.sample]
max-context = 1024
tools-support = false

[runtime.services.capcheck.models.sample.capabilities]
%s
|}
      capabilities
  in
  List.iter
    (fun key ->
       match Runtime_toml.parse_string (config (key ^ " = true")) with
       | Ok _ -> failf "unknown model capability %S was accepted" key
       | Error errors ->
         check bool "the rejection names the model capability key" true
           (List.exists
              (fun (e : Runtime_toml.parse_error) ->
                 String.equal
                   e.path
                   ("runtime.services.capcheck.models.sample.capabilities." ^ key))
              errors))
    [ "supports-native-streaming"; "supports-tool-choise" ];
  let known =
    {|supports-tool-choice = false
supports-image-input = true
max-output-tokens = 512
thinking-control-format = "chat-template-token"
thinking-control-token = "<|think|>"
reasoning-streaming-format = "none"|}
  in
  List.iter
    (fun capabilities ->
       match Runtime_toml.parse_string (config capabilities) with
       | Error errors ->
         failf "valid model capabilities rejected: %s"
           (String.concat "; "
              (List.map (fun (e : Runtime_toml.parse_error) -> e.message) errors))
       | Ok _ -> ())
    [ ""; known ]

(* PR-6 (bugs #14/#15/#36): a model's [max-context] is optional — a runtime
   can resolve its effective context window from the runtime.toml override,
   the AGENT_CORE capability catalog, or the override clamped by the catalog cap.
   The four cases below cover [Runtime_instance.resolve_max_context_of_runtime]'s
   full match; the fifth covers the assignment-document default-rider join
   (bug #14) that [Server_dashboard_runtime_resolved_json.assignment_json]
   depends on. *)

let test_runtime_max_context_capability_only_uses_catalog_cap () =
  let catalog =
    ollama_cloud_provider_row
    ^ "[[models]]\n\
     model_id = \"cap-only-model\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 4096\n"
  in
  let runtime_toml =
    "[providers.ollama_cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://ollama.com/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"ollama_cloud\", model = \"cap-only-model\" }]\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "capability-only max-context should load: %s" msg
         | Ok () ->
           (match Runtime.get_runtime_by_id "ollama_cloud.cap-only-model" with
            | None -> fail "expected ollama_cloud.cap-only-model runtime"
            | Some rt ->
              check (option (pair int string)) "capability-derived max-context"
                (Some (4096, "capability"))
                (Runtime_instance.resolve_max_context_of_runtime rt
                 |> Option.map (fun (n, source) ->
                   n, Runtime_instance.max_context_source_to_string source)))))

let test_runtime_max_context_override_below_cap_wins_as_override () =
  let catalog =
    "[[models]]\n\
     model_id = \"override-under-cap\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 8192\n"
  in
  let runtime_toml =
    "[providers.ollama_cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://ollama.com/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"ollama_cloud\", model = \"override-under-cap\" }]\n\
     \n\
     [runtime.services.ollama_cloud.models.override-under-cap]\n\
     max-context = 2048\n\
     tools-support = false\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "override-below-cap should load: %s" msg
         | Ok () ->
           (match Runtime.get_runtime_by_id "ollama_cloud.override-under-cap" with
            | None -> fail "expected ollama_cloud.override-under-cap runtime"
            | Some rt ->
              check (option (pair int string)) "override wins under the catalog cap"
                (Some (2048, "binding_override"))
                (Runtime_instance.resolve_max_context_of_runtime rt
                 |> Option.map (fun (n, source) ->
                   n, Runtime_instance.max_context_source_to_string source)))))

let test_runtime_max_context_override_above_cap_is_clamped () =
  let catalog =
    "[[models]]\n\
     model_id = \"override-over-cap\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 8192\n"
  in
  let runtime_toml =
    "[providers.ollama_cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://ollama.com/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"ollama_cloud\", model = \"override-over-cap\" }]\n\
     \n\
     [runtime.services.ollama_cloud.models.override-over-cap]\n\
     max-context = 16384\n\
     tools-support = false\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "override-above-cap should load (clamped): %s" msg
         | Ok () ->
           (match Runtime.get_runtime_by_id "ollama_cloud.override-over-cap" with
            | None -> fail "expected ollama_cloud.override-over-cap runtime"
            | Some rt ->
              check (option (pair int string))
                "override above the catalog cap is clamped to the cap"
                (Some (8192, "binding_override_clamped_by_capability"))
                (Runtime_instance.resolve_max_context_of_runtime rt
                 |> Option.map (fun (n, source) ->
                   n, Runtime_instance.max_context_source_to_string source)));
           let meta =
             match
               Masc_test_deps.meta_of_json_fixture
                 (`Assoc
                    [ "name", `String "direct-cap-clamp"
                    ; "trace_id", `String "test-direct-cap-clamp"
                    ])
             with
             | Ok meta -> { meta with max_context_override = Some 128000 }
             | Error detail -> failf "direct meta fixture failed: %s" detail
           in
           match
             Keeper_unified_turn_pre_dispatch.build_runtime_execution
               ~meta
               ~runtime_id:(Keeper_meta_contract.runtime_id_of_meta meta)
               ~deferred_runtime_lane:None
           with
           | Error error ->
             failf
               "direct runtime execution should resolve: %s"
               (Agent_core.Error.to_string error)
           | Ok execution ->
             check int
               "direct first attempt receives the provider-effective budget"
               8192
               execution.max_context;
             check int
               "direct execution preserves the resolved effective budget"
               8192
               execution.max_context_resolution.effective_budget;
             check (option int)
               "direct execution retains the requested override for diagnostics"
               (Some 128000)
               execution.max_context_resolution.requested_override))

(* #28765: the observed incident shape — a 1,048,576-window lane entry
   point whose sibling has a 203,000 window. The turn
   budget must be the smallest candidate window, because the prompt is
   shaped once and any candidate can serve it. *)
let test_lane_budget_is_bound_by_smallest_candidate_window () =
  let catalog =
    "[[models]]\n\
     model_id = \"lane-big\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 1048576\n\
     \n\
     [[models]]\n\
     model_id = \"lane-small\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 203000\n"
  in
  let runtime_toml =
    "[providers.ollama_cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://ollama.com/v1\"\n\
     \n\
     [runtime]\n\
     default = \"ollama_cloud.lane-big\"\n\
     \n\
     [runtime.orders.\"ollama_cloud.lane-big\"]\n\
     steps = [\n\
     \  { service = \"ollama_cloud\", model = \"lane-big\" },\n\
     \  { service = \"ollama_cloud\", model = \"lane-small\" },\n\
     ]\n\
     \n\
     [runtime.services.ollama_cloud.models.lane-big]\n\
     max-context = 1048576\n\
     tools-support = false\n\
     \n\
     [runtime.services.ollama_cloud.models.lane-small]\n\
     max-context = 203000\n\
     tools-support = false\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "lane fixture should load: %s" msg
         | Ok () ->
           let meta =
             match
               Masc_test_deps.meta_of_json_fixture
                 (`Assoc
                    [ "name", `String "lane-min-budget"
                    ; "trace_id", `String "test-lane-min-budget"
                    ])
             with
             | Ok meta -> meta
             | Error detail -> failf "lane meta fixture failed: %s" detail
           in
           match
             Keeper_unified_turn_pre_dispatch.build_runtime_execution
               ~meta
               ~runtime_id:"ollama_cloud.lane-big"
               ~deferred_runtime_lane:None
           with
           | Error error ->
             failf
               "lane execution should resolve: %s"
               (Agent_core.Error.to_string error)
           | Ok execution ->
             check int
               "turn budget is the smallest lane candidate window"
               203000
               execution.max_context;
             check int
               "stored resolution is the binding candidate's"
               203000
               execution.max_context_resolution.effective_budget;
             check string "budget identifies the limiting binding"
               "ollama_cloud.lane-small" execution.max_context_resolution.budget_runtime_id;
             let visited = ref [] in
             let lookup id =
               visited := id :: !visited;
               Runtime.get_runtime_by_id id
             in
             let narrowed =
               Keeper_context_runtime.resolve_lane_budget
                 ~lookup ~entry_runtime_id:"ollama_cloud.lane-big"
                 ~remaining_ids:
                   [ "gone.a"; "ollama_cloud.lane-small"; "gone.a"
                   ; "ollama_cloud.lane-big"; "gone.b"; "ollama_cloud.lane-small" ]
                 ~requested_override:(Some 120000)
             in
             (match narrowed with
              | Error err -> fail (Keeper_context_runtime.max_context_resolution_error_to_string err)
              | Ok budget ->
                check (list string) "overlapping deferred and entry walks read each binding once"
                  [ "ollama_cloud.lane-big"; "gone.a"; "ollama_cloud.lane-small"; "gone.b" ]
                  (List.rev !visited);
                check (list string) "missing siblings retain first-seen order"
                  [ "gone.a"; "gone.b" ] budget.unresolved_candidates;
                check int "operator request bounds both windows" 120000 budget.limiting.effective_budget;
                check string "on equal effective budgets the entry remains the witness"
                  "ollama_cloud.lane-big" budget.limiting.budget_runtime_id);
             check string
               "execution keeps the entry-point runtime id"
               "ollama_cloud.lane-big"
               execution.runtime_id))

(* #38503: a deferred walk resumes at [next_runtime_id] and then rotates
   through [later_runtime_ids]. The prompt is shaped once, so the budget is the
   smallest window among all of them, not the next candidate's alone. *)
let test_deferred_budget_is_bound_by_a_later_candidate_window () =
  let catalog =
    "[[models]]\n\
     model_id = \"deferred-big\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 1048576\n\
     \n\
     [[models]]\n\
     model_id = \"deferred-mid\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 300000\n\
     \n\
     [[models]]\n\
     model_id = \"deferred-small\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 203000\n"
  in
  let runtime_toml =
    "[providers.ollama_cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://ollama.com/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"ollama_cloud\", model = \"deferred-big\" }]\n\
     \n\
     [runtime.orders.mid]\n\
     steps = [{ service = \"ollama_cloud\", model = \"deferred-mid\", temperature = 0.35 }]\n\
     \n\
     [runtime.orders.\"ollama_cloud.deferred-mid-temperature-0.35\"]\n\
     steps = [{ service = \"ollama_cloud\", model = \"deferred-small\", temperature = 0.15 }]\n\
     \n\
     [runtime.services.ollama_cloud.models.deferred-big]\n\
     max-context = 1048576\n\
     tools-support = false\n\
     \n\
     [runtime.services.ollama_cloud.models.deferred-mid]\n\
     max-context = 300000\n\
     tools-support = false\n\
     \n\
     [runtime.services.ollama_cloud.models.deferred-small]\n\
     max-context = 203000\n\
     tools-support = false\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "deferred fixture should load: %s" msg
         | Ok () ->
           let meta =
             match
               Masc_test_deps.meta_of_json_fixture
                 (`Assoc
                    [ "name", `String "deferred-min-budget"
                    ; "trace_id", `String "test-deferred-min-budget"
                    ])
             with
             | Ok meta -> meta
             | Error detail -> failf "deferred meta fixture failed: %s" detail
           in
           let hint =
             Keeper_turn_driver.restore_deferred_runtime_lane
               ~assignment_id:"ollama_cloud.deferred-big"
               ~failed_runtime_id:"ollama_cloud.deferred-big"
               ~next_runtime_id:"ollama_cloud.deferred-mid-temperature-0.35"
               ~later_runtime_ids:[ "ollama_cloud.deferred-small-temperature-0.15" ]
               ~failure:(Agent_core.Error.Internal "first candidate failed")
           in
           let hint_with_unknown_later =
             Keeper_turn_driver.restore_deferred_runtime_lane
               ~assignment_id:"ollama_cloud.deferred-big"
               ~failed_runtime_id:"ollama_cloud.deferred-big"
               ~next_runtime_id:"ollama_cloud.deferred-mid-temperature-0.35"
               ~later_runtime_ids:[ "ollama_cloud.absent" ]
               ~failure:(Agent_core.Error.Internal "first candidate failed")
           in
           let execution ~runtime_id ~deferred_runtime_lane =
             Keeper_unified_turn_pre_dispatch.build_runtime_execution
               ~meta
               ~runtime_id
               ~deferred_runtime_lane
           in
           let max_context ~runtime_id ~deferred_runtime_lane =
             match execution ~runtime_id ~deferred_runtime_lane with
             | Error error ->
               failf
                 "deferred execution should resolve: %s"
                 (Agent_core.Error.to_string error)
             | Ok execution -> execution.max_context
           in
           check int
             "a fresh request uses the same-named lane"
             203000
             (max_context ~runtime_id:"ollama_cloud.deferred-mid-temperature-0.35" ~deferred_runtime_lane:None);
           check int
             "the budget is the smallest window of the resumed suffix"
             203000
             (max_context
                ~runtime_id:"ollama_cloud.deferred-mid-temperature-0.35"
                ~deferred_runtime_lane:(Some hint));
           (match execution ~runtime_id:"ollama_cloud.deferred-mid-temperature-0.35"
                    ~deferred_runtime_lane:(Some hint_with_unknown_later) with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok execution ->
              check string "a resumed binding is never reinterpreted as a lane"
                "ollama_cloud.deferred-mid-temperature-0.35" execution.max_context_resolution.budget_runtime_id;
              check (float 0.) "the resumed head sets temperature"
                0.35 execution.temperature);
           (match execution ~runtime_id:"ollama_cloud.deferred-mid-temperature-0.35" ~deferred_runtime_lane:(Some hint) with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok execution ->
              check string "resumed suffix shares its limit and witness"
                "ollama_cloud.deferred-small-temperature-0.15" execution.max_context_resolution.budget_runtime_id);
           check int
             "a later candidate with no resolvable window does not bound the turn"
             300000
             (max_context
                ~runtime_id:"ollama_cloud.deferred-mid-temperature-0.35"
                ~deferred_runtime_lane:(Some hint_with_unknown_later));
           match execution ~runtime_id:"ollama_cloud.deferred-big" ~deferred_runtime_lane:(Some hint) with
           | Error _ -> ()
           | Ok _ -> fail "a hint that resumes at another runtime was accepted"))

let test_runtime_max_context_missing_both_sources_rejected_at_load () =
  let runtime_toml =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"nocap\" }]\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match load_list_text ~config_path:path with
         | Ok _ ->
           fail
             "runtime with no max-context override and no capability catalog \
              row should be rejected at load (fail-closed, no silent \
              default)"
         | Error msg ->
           check bool "load error names the max-context field" true
             (String_util.contains_substring msg "max-context")))

(* A binding table may take its window from the account, the model's row or the
   catalog, and one that finds none has a refusal of its own. *)
let test_a_binding_without_a_window_is_rejected_at_load () =
  with_temp_runtime_toml
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [models.nocap]\n\
     api-name = \"nocap\"\n\
     \n\
     [local.nocap]\n\
     \n\
     [runtime]\n\
     default = \"local.nocap\"\n"
    (fun path ->
       match Runtime.load_list ~config_path:path with
       | Error (Runtime_config_error.Max_context_absent { runtime_id; _ } as failure) ->
         check string "the runtime without a window" "local.nocap" runtime_id;
         check bool "load error names the max-context field" true
           (String_util.contains_substring
              (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
              "max-context")
       | Error failure ->
         failf "refused for another reason: %s"
           (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
       | Ok _ -> fail "a binding with no window and no catalog row loaded")

let test_resolved_routing_snapshot_survives_lane_reload () =
  let original = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore original) (fun () ->
    let config models = Printf.sprintf {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime]
default = "primary"
[runtime.orders.primary]
steps = [%s]
[runtime.assignments]
reviewer = "primary"
[runtime.services.local.models.a]
max-context = 1024
tools-support = false
[runtime.services.local.models.b]
max-context = 1024
tools-support = false
|} (String.concat ", "
      (List.map (Printf.sprintf {|{ service = "local", model = %S }|}) models)) in
    with_temp_runtime_toml (config ["a"; "b"]) (fun before_path ->
      (match Runtime.init_default ~config_path:before_path with
       | Ok () -> () | Error message -> fail message);
      let saved = Runtime.For_testing.snapshot () in
      let before = Runtime.dashboard_runtime_resolved_snapshot () in
      let routing = Runtime.Routing.capture () in
      let assignment = Runtime.Routing.resolve_assignment routing "primary" in
      let lookup = Runtime.Routing.get_runtime_by_id routing in
      let initial_binding = Option.get (lookup "local.a") in
      let check_published snapshot =
        let rows = snapshot.Runtime.rs_runtimes in
        check (list string) "declaration order survives indexed lookup"
          (List.map (fun (runtime : Runtime_instance.t) -> runtime.id) rows) (Runtime.get_runtime_ids ());
        List.iter (fun (runtime : Runtime_instance.t) ->
          check bool "lookup and ordered view share the published binding" true
            (match Runtime.get_runtime_by_id runtime.id with
             | Some selected -> selected == runtime
             | None -> false);
          check bool "explicit and loaded verifier tables agree" true
            (Runtime.verifier_cli_slot_admission ~runtime_id:runtime.id =
             Runtime.verifier_cli_slot_admission_in ~runtimes:rows
               ~lane_ids:(List.map Runtime_lane.id snapshot.rs_lanes) ~runtime_id:runtime.id)) rows;
        check (option string) "assignment uses the same publication"
          (List.assoc_opt "reviewer" snapshot.rs_assignments)
          (Runtime.runtime_id_for_keeper "reviewer");
        check bool "an unknown binding is still missing" true
          (Option.is_none (Runtime.get_runtime_by_id "local.absent"))
      in
      check_published before;
      with_temp_runtime_toml (config ["b"; "a"]) (fun after_path ->
        (match Runtime.init_default ~config_path:after_path with
         | Ok () -> () | Error message -> fail message);
        let after = Runtime.dashboard_runtime_resolved_snapshot () in
        check_published after;
        let first =
          match assignment with
          | `Lane lane -> List.hd (Runtime_lane.ordered_candidates lane)
          | `Missing | `Unavailable _ -> fail "initial route did not resolve"
        in
        check string "the budget starts from the captured lane" "local.a" first;
        check bool "concurrent reload cannot substitute a different binding" true
          (Option.get (lookup first) == initial_binding);
        check bool "the new publication really changed" true
          (Option.get (Runtime.get_runtime_by_id first) != initial_binding);
        Runtime.For_testing.restore saved;
        check_published before;
        let candidates snapshot = match snapshot.Runtime.rs_resolve_assignment "primary" with
          | `Lane lane -> Runtime_lane.ordered_candidates lane
          | `Missing | `Unavailable _ -> fail "declared primary lane did not resolve" in
        check (list string) "captured resolver retains the old lane order"
          ["local.a"; "local.b"] (candidates before);
        check (list string) "new resolver follows the reloaded lane order"
          ["local.b"; "local.a"] (candidates after);
        check (option string) "old default agrees with old lane head"
          (Some "local.a") (Option.map (fun (rt : Runtime_instance.t) -> rt.id) before.rs_default_runtime);
        check (option string) "new default agrees with new lane head"
          (Some "local.b") (Option.map (fun (rt : Runtime_instance.t) -> rt.id) after.rs_default_runtime))))

let test_runtime_assignment_default_rider_resolves_to_default_runtime () =
  let runtime_toml =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"good\" }]\n\
     \n\
     [runtime.services.local.models.good]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "runtime init_default should load: %s" msg
         | Ok () ->
           (* Bug #14: a keeper absent from [runtime.assignments] is not
              "unrouted" — it rides [runtime].default. The resolved document's
              assignment join ([Server_dashboard_runtime_resolved_json
              .assignment_json]) depends on exactly this fallback pair. *)
           check (option string) "unassigned keeper has no explicit assignment"
             None
             (Runtime.runtime_id_for_keeper "keeper_with_no_assignment");
           check string
             "unassigned keeper's default rider resolves to [runtime].default"
             "local.good"
             (Runtime.get_default_runtime_id ())))

let codex_app_server_runtime_toml ?credential ?(options = "") () =
  let credential = Option.value credential ~default:"" in
  Printf.sprintf
    "[providers.codex]\n\
     protocol = \"codex-app-server\"\n\
     command = \"codex\"\n\
     %s\n\
     %s\n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"codex\", model = \"gpt-5.6-sol\" }]\n\
     \n\
     [runtime.services.codex.models.\"gpt-5.6-sol\"]\n\
     max-context = 400000\n"
    options
    credential
;;

let test_codex_app_server_materializes_as_turn_runtime () =
  with_temp_runtime_toml (codex_app_server_runtime_toml ()) (fun path ->
    without_an_installed_client @@ fun () ->
    match load_list_text ~config_path:path with
    | Error error -> failf "codex-app-server runtime should load: %s" error
    | Ok (runtimes, default, _, _, _) ->
      check int "one runtime" 1 (List.length runtimes);
      check string "default id" "codex.gpt-5.6-sol" default.id;
      let kind api_format =
        Runtime_schema.exact_slot_kind_key
          (Runtime_schema.exact_slot_kind_of_api_format api_format)
      in
      check string "a Codex binding is a CLI slot" "cli" (kind default.provider.api_format);
      check string "an HTTP binding is an HTTP slot" "http"
        (kind Runtime_schema.Chat_completions_api);
      check string "an ACP client is a CLI slot" "cli" (kind Runtime_schema.Acp_runtime);
      (match default.execution with
       | Runtime_execution.Agent_core _
       | Runtime_execution.Claude_code _ ->
         fail "codex-app-server was incorrectly materialized as agent_core"
       | Runtime_execution.Codex_app_server config ->
         check string "cli path, as configured when no client is installed" "codex"
           config.cli_path;
         check (option string) "model" (Some "gpt-5.6-sol") config.model
       | Runtime_execution.Acp _ ->
         fail "codex-app-server was incorrectly materialized as acp"))
;;

let antigravity_acp_runtime_toml ~credential =
  Printf.sprintf
    "[providers.antigravity]\n\
     protocol = \"acp\"\n\
     driver = \"antigravity\"\n\
     command = \"agy\"\n\
     args = [\"acp\"]\n\
     %s\n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"antigravity\", model = \"gemini\" }]\n\
     \n\
     [runtime.services.antigravity.models.gemini]\n\
     max-context = 128000\n"
    credential
;;

(* A "~/" credential path is the operator's home at read time. The seed
   config ships the Antigravity token that way, one file for every workspace
   on a machine, and [Runtime_adapter]'s absolute-path rule sees the expanded
   value rather than the tilde. *)
let test_file_credential_path_expands_home () =
  with_temp_runtime_toml
    (antigravity_acp_runtime_toml
       ~credential:
         "[providers.antigravity.credentials]\n\
          type = \"file\"\n\
          path = \"~/.gemini/antigravity-cli/antigravity-oauth-token\"")
    (fun path ->
       without_an_installed_client @@ fun () ->
       (* Read after the client is hidden: that step moves HOME. *)
       let home =
         match Sys.getenv_opt "HOME" with
         | Some home when home <> "" -> home
         | Some _ | None -> fail "HOME must be set for this case"
       in
       match load_list_text ~config_path:path with
       | Error error -> failf "ACP Antigravity runtime should load: %s" error
       | Ok (_, default, _, _, _) ->
         (match default.execution with
          | Runtime_execution.Acp config ->
            check
              (option string)
              "OAuth source is the home-expanded path"
              (Some (Filename.concat home ".gemini/antigravity-cli/antigravity-oauth-token"))
              config.oauth_source
          | Runtime_execution.Agent_core _
          | Runtime_execution.Claude_code _
          | Runtime_execution.Codex_app_server _ ->
            fail "ACP Antigravity runtime expected"))
;;

let test_acp_options_are_protocol_scoped () =
  with_temp_runtime_toml
    (codex_app_server_runtime_toml
       ~options:"effort = \"high\""
       ())
    (fun path ->
       match load_list_text ~config_path:path with
       | Ok _ -> fail "codex-app-server silently admitted an ACP option"
       | Error error ->
         check bool "diagnostic names scoped option" true
           (String_util.contains_substring
              error
              "effort is valid only for protocol acp"))
;;

let test_codex_app_server_rejects_declared_credentials () =
  let credential =
    "[providers.codex.credentials]\n\
     type = \"env\"\n\
     key = \"OPENAI_API_KEY\""
  in
  with_temp_runtime_toml
    (codex_app_server_runtime_toml ~credential ())
    (fun path ->
       match load_list_text ~config_path:path with
       | Ok _ -> fail "codex-app-server incorrectly admitted declared credentials"
       | Error error ->
         check bool "diagnostic names official subscription ownership" true
           (String_util.contains_substring
              error
              "official Codex client owns subscription login"))
;;

let acp_runtime_toml ?(options = "") () =
  Printf.sprintf
    "[providers.vibe_acp]\n\
     protocol = \"acp\"\n\
     driver = \"mistral_vibe\"\n\
     command = \"vibe-acp\"\n\
     %s\n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"mistral_vibe\", model = \"vibe\" }]\n\
     \n\
     [runtime.services.mistral_vibe.models.vibe]\n\
     max-context = 262144\n"
    options
;;

(* An ACP provider has no silence deadline: none of its requests ends on
   quiet. A config written before carries [timeout-s] or
   [admission-timeout-s]; it fails to load and names the key, so the operator
   deletes it rather than believing it still bounds anything. *)
let test_acp_loads_without_timeout_keys () =
  with_temp_runtime_toml (acp_runtime_toml ()) (fun path ->
    without_an_installed_client @@ fun () ->
    match load_list_text ~config_path:path with
    | Error error -> failf "acp runtime should load: %s" error
    | Ok (_, default, _, _, _) ->
      (match default.execution with
       | Runtime_execution.Acp _ -> ()
       | Runtime_execution.Agent_core _
       | Runtime_execution.Claude_code _
       | Runtime_execution.Codex_app_server _ ->
         fail "acp was materialized through the wrong execution owner"));;

let test_acp_refuses_timeout_keys () =
  List.iter
    (fun key ->
       with_temp_runtime_toml
         (acp_runtime_toml ~options:(Printf.sprintf "%s = 180.0" key) ())
         (fun path ->
            match load_list_text ~config_path:path with
            | Ok _ -> failf "an ACP provider with %s must not load" key
            | Error error ->
              check bool (key ^ " is named in the refusal") true
                (String_util.contains_substring error ("vibe_acp." ^ key))))
    [ "timeout-s"; "admission-timeout-s" ];;

(* [lsp.servers] names the command that starts a language's server. The
   language is a closed sum in the client, so a key that names none is a
   typo the operator should hear about at load; a value that is not the
   executable and its arguments cannot start anything. *)
let lsp_probe_config tail =
  "[providers.probe]\nprotocol = \"openai-compatible-http\"\n\
   endpoint = \"http://127.0.0.1:1/v1\"\n"
  ^ tail

let error_messages (errors : Runtime_toml.parse_error list) =
  String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors)

let test_lsp_servers_reads_a_command_per_language () =
  match
    Runtime_toml.parse_string
      (lsp_probe_config
         "[lsp.servers]\npython = [\"pyright-langserver\", \"--stdio\"]\nocaml = [\"ocamllsp\"]\n")
  with
  | Error errors -> failf "two servers must parse: %s" (error_messages errors)
  | Ok config ->
    check
      (list (pair string (pair string (list string))))
      "each entry is the executable and its argv, in the order written"
      [ ("python", ("pyright-langserver", [ "pyright-langserver"; "--stdio" ]))
      ; ("ocaml", ("ocamllsp", [ "ocamllsp" ]))
      ]
      config.Runtime_schema.lsp_servers
;;

(* [typesafeai] is the lane's table; the key is not in it. A key the table
   leaves out, or the whole table, is read from the runtime.toml this build
   carries; a key written is read strictly, so a misspelt key is a load
   error. *)
let typesafeai_table =
  "[typesafeai]\nenabled = false\n\
   destinations = [\n\
   \  { endpoint = \"http://127.0.0.1:9/judge\", model = \"jev-1.13\", api_key_env = \"TYPESAFEAI_API_KEY\" },\n\
   \  { endpoint = \"http://127.0.0.1:9/reserve\", model = \"~typesafe/jev-latest\", api_key_env = \"OPENROUTER_API_KEY\" },\n\
   ]\n\
   board_attention = false\nboard_attention_confidence_floor = 0.45\n\
   context_review = true\nskill_applicability = true\nworkspace_memory_selection_enabled = true\n\
   excluded_keepers = [\"kidsnote-slack-context-collector\", \"other\"]\n"
;;

let typesafeai_document text =
  match Otoml.Parser.from_string_result text with
  | Ok document -> document
  | Error detail -> failf "the fixture must parse: %s" detail
;;

(* Two ways into the same values: a runtime.toml without the table, and the
   build file's own table read as a present one. The second also proves that
   table writes every key, since it may read no other file. *)
let test_typesafeai_absent_is_the_shipped_table () =
  let shipped_document =
    match Shipped_runtime_toml.document () with
    | Ok document -> document
    | Error detail -> failf "this build's runtime.toml must parse: %s" detail
  in
  match
    ( Runtime_toml.parse_string (lsp_probe_config "")
    , Runtime_toml.parse_typesafeai
        ~shipped:(fun () -> Error "a table that writes every key reads no other file")
        shipped_document )
  with
  | Error errors, (Ok _ | Error _) -> failf "no [typesafeai] must parse: %s" (error_messages errors)
  | Ok _, Error errors ->
    failf "this build's [typesafeai] must write every key: %s" (error_messages errors)
  | Ok config, Ok shipped ->
    check bool "the values of this build's [typesafeai]" true
      (Runtime_schema.equal_typesafeai shipped config.Runtime_schema.typesafeai)
;;

let test_typesafeai_reads_the_whole_table () =
  match Runtime_toml.parse_string (lsp_probe_config typesafeai_table) with
  | Error errors -> failf "the table must parse: %s" (error_messages errors)
  | Ok config ->
    let t = config.Runtime_schema.typesafeai in
    check bool "enabled" false t.Runtime_schema.lane_enabled;
    let first, rest = t.Runtime_schema.destinations in
    check string "first endpoint" "http://127.0.0.1:9/judge" first.Runtime_schema.endpoint;
    check string "first model" "jev-1.13" first.Runtime_schema.model;
    check string "first key variable" "TYPESAFEAI_API_KEY" first.Runtime_schema.api_key_env;
    (match rest with
     | [ second ] ->
       check string "second endpoint" "http://127.0.0.1:9/reserve" second.Runtime_schema.endpoint;
       check string "second model" "~typesafe/jev-latest" second.Runtime_schema.model;
       check string "second key variable" "OPENROUTER_API_KEY" second.Runtime_schema.api_key_env
     | _ -> failf "two destinations, in order; got %d after the first" (List.length rest));
    check bool "board_attention" false t.Runtime_schema.board_attention;
    check (float 0.0) "board_attention_confidence_floor" 0.45
      t.Runtime_schema.board_attention_confidence_floor;
    check bool "Context review enabled" true t.Runtime_schema.context_review;
    check bool "Skill applicability enabled" true t.Runtime_schema.skill_applicability;
    check bool "Shared memory selection enabled" true t.Runtime_schema.workspace_memory_selection_enabled;
    check (list string) "excluded keepers, in order"
      [ "kidsnote-slack-context-collector"; "other" ]
      t.Runtime_schema.excluded_keepers
;;

let test_typesafeai_reads_destinations_written_as_table_headers () =
  let tail =
    "[[typesafeai.destinations]]\nendpoint = \"http://127.0.0.1:9/judge\"\nmodel = \"jev-1.13\"\n\
     api_key_env = \"TYPESAFEAI_API_KEY\"\n\
     [[typesafeai.destinations]]\nendpoint = \"http://127.0.0.1:9/reserve\"\n\
     model = \"~typesafe/jev-latest\"\napi_key_env = \"OPENROUTER_API_KEY\"\n"
  in
  match Runtime_toml.parse_string (lsp_probe_config tail) with
  | Error errors -> failf "table headers must parse: %s" (error_messages errors)
  | Ok config ->
    let first, rest = config.Runtime_schema.typesafeai.Runtime_schema.destinations in
    check string "first endpoint" "http://127.0.0.1:9/judge" first.Runtime_schema.endpoint;
    check (list string) "the rest, in order" [ "http://127.0.0.1:9/reserve" ]
      (List.map (fun (d : Runtime_schema.typesafeai_destination) -> d.endpoint) rest)
;;

let has_substring haystack needle =
  let n = String.length needle and h = String.length haystack in
  let rec go i = i + n <= h && (String.sub haystack i n = needle || go (i + 1)) in
  n = 0 || go 0
;;

let typesafeai_rejects ~what tail expected =
  match Runtime_toml.parse_string (lsp_probe_config tail) with
  | Ok _ -> failf "%s must not parse" what
  | Error errors ->
    let messages = error_messages errors in
    if not (has_substring messages expected)
    then failf "%s: expected %S in %S" what expected messages
;;

let test_typesafeai_refuses_a_stray_key () =
  typesafeai_rejects ~what:"a stray [typesafeai] key"
    "[typesafeai]\nabsorb_gate = true\n" "unknown [typesafeai] key \"absorb_gate\"";
  typesafeai_rejects ~what:"a sub-table where a switch is expected"
    "[typesafeai.context_review]\nenabled = true\n" "context_review must be a boolean";
  typesafeai_rejects ~what:"nonboolean shared-memory selection opt-in"
    "[typesafeai]\nworkspace_memory_selection_enabled = \"true\"\n"
    "workspace_memory_selection_enabled must be a boolean"
;;

(* otoml's strict float getter still reads a TOML integer, so the two
   boundaries can be written as 0 and 1. *)
let test_typesafeai_reads_integer_confidence_floor_boundaries () =
  List.iter
    (fun (literal, expected) ->
       let tail = "[typesafeai]\nboard_attention_confidence_floor = " ^ literal ^ "\n" in
       match Runtime_toml.parse_string (lsp_probe_config tail) with
       | Error errors ->
         failf "floor %s must parse: %s" literal (error_messages errors)
       | Ok config ->
         check (float 0.0) ("floor " ^ literal) expected
           config.Runtime_schema.typesafeai.Runtime_schema.board_attention_confidence_floor)
    [ "0", 0.0; "1", 1.0 ]
;;

let test_typesafeai_refuses_a_confidence_floor_outside_0_to_1 () =
  typesafeai_rejects ~what:"a floor above 1"
    "[typesafeai]\nboard_attention_confidence_floor = 1.5\n" "must be a number from 0 to 1";
  typesafeai_rejects ~what:"a negative floor"
    "[typesafeai]\nboard_attention_confidence_floor = -0.1\n" "must be a number from 0 to 1";
  typesafeai_rejects ~what:"a floor that is not a number"
    "[typesafeai]\nboard_attention_confidence_floor = \"low\"\n"
    "board_attention_confidence_floor must be a float"
;;

let test_typesafeai_refuses_a_value_that_names_nothing () =
  typesafeai_rejects ~what:"the endpoint key the table no longer reads"
    "[typesafeai]\nendpoint = \"http://127.0.0.1:9/judge\"\n" "unknown [typesafeai] key \"endpoint\"";
  typesafeai_rejects ~what:"a blank destination endpoint"
    "[typesafeai]\ndestinations = [{ endpoint = \"  \", model = \"m\", api_key_env = \"K\" }]\n"
    "endpoint must be non-empty";
  typesafeai_rejects ~what:"a destination without its key variable"
    "[typesafeai]\ndestinations = [{ endpoint = \"http://127.0.0.1:9/judge\", model = \"m\" }]\n"
    "api_key_env is required";
  typesafeai_rejects ~what:"a key variable with whitespace"
    "[typesafeai]\ndestinations = [{ endpoint = \"http://127.0.0.1:9/judge\", model = \"m\", api_key_env = \"A B\" }]\n"
    "must name an environment variable without whitespace";
  typesafeai_rejects ~what:"a stray destination key"
    "[typesafeai]\ndestinations = [{ endpoint = \"http://127.0.0.1:9/judge\", model = \"m\", api_key_env = \"K\", key = \"secret\" }]\n"
    "unknown [typesafeai.destinations[0]] key \"key\"";
  typesafeai_rejects ~what:"an empty destination list"
    "[typesafeai]\ndestinations = []\n" "destinations must name at least one server";
  typesafeai_rejects ~what:"the same server and model twice"
    "[typesafeai]\ndestinations = [{ endpoint = \"http://127.0.0.1:9/judge\", model = \"m\", api_key_env = \"K\" }, { endpoint = \"http://127.0.0.1:9/judge\", model = \"m\", api_key_env = \"L\" }]\n"
    "is listed twice";
  typesafeai_rejects ~what:"destinations that is not an array"
    "[typesafeai]\ndestinations = \"http://127.0.0.1:9/judge\"\n" "destinations must be an array of tables";
  typesafeai_rejects ~what:"a keeper name with whitespace"
    "[typesafeai]\nexcluded_keepers = [\"a b\"]\n" "must be non-empty without whitespace";
  typesafeai_rejects ~what:"a blank keeper name"
    "[typesafeai]\nexcluded_keepers = [\"\"]\n"
    "typesafeai.excluded_keepers: keeper name \"\" must be non-empty without whitespace";
  typesafeai_rejects ~what:"a non-string keeper list"
    "[typesafeai]\nexcluded_keepers = [1]\n" "excluded_keepers must be an array of strings";
  typesafeai_rejects ~what:"a non-boolean switch" "[typesafeai]\nenabled = \"yes\"\n" "enabled must be a boolean"
;;

(* A workspace table names what it changes. Each key it leaves out comes from
   the build's table, here [typesafeai_table], whose every value differs from
   the workspace's. *)
let test_typesafeai_reads_a_left_out_key_from_the_shipped_table () =
  match
    Runtime_toml.parse_typesafeai
      ~shipped:(fun () -> Ok (typesafeai_document typesafeai_table))
      (typesafeai_document "[typesafeai]\nenabled = true\ncontext_review = false\n")
  with
  | Error errors -> failf "a table that leaves keys out must parse: %s" (error_messages errors)
  | Ok t ->
    check bool "the workspace's enabled" true t.Runtime_schema.lane_enabled;
    check bool "the workspace's context_review" false t.Runtime_schema.context_review;
    let first, rest = t.Runtime_schema.destinations in
    check (list string) "the shipped destinations, in order"
      [ "http://127.0.0.1:9/judge"; "http://127.0.0.1:9/reserve" ]
      (List.map (fun (d : Runtime_schema.typesafeai_destination) -> d.endpoint) (first :: rest));
    check bool "the shipped board_attention" false t.Runtime_schema.board_attention;
    check (float 0.0) "the shipped board_attention_confidence_floor" 0.45
      t.Runtime_schema.board_attention_confidence_floor;
    check (list string) "the shipped excluded_keepers"
      [ "kidsnote-slack-context-collector"; "other" ]
      t.Runtime_schema.excluded_keepers
;;

(* The code holds no value of its own: a key neither file writes is a load
   error, and so is a build file that cannot supply the table. *)
let test_typesafeai_refuses_a_key_neither_file_writes () =
  let refuses ~what ~shipped workspace expected =
    match
      Runtime_toml.parse_typesafeai ~shipped:(fun () -> shipped) (typesafeai_document workspace)
    with
    | Ok _ -> failf "%s must not parse" what
    | Error errors ->
      let messages = error_messages errors in
      if not (has_substring messages expected)
      then failf "%s: expected %S in %S" what expected messages
  in
  refuses ~what:"a table in neither file"
    ~shipped:(Ok (typesafeai_document "[otel]\nenabled = false\n"))
    "" "has no [typesafeai] table";
  refuses ~what:"a key in neither table"
    ~shipped:(Ok (typesafeai_document "[typesafeai]\nenabled = true\n"))
    "[typesafeai]\ncontext_review = false\n"
    "typesafeai.destinations: destinations is in neither this runtime.toml nor the one this \
     masc build carries";
  refuses ~what:"a build file that cannot be read"
    ~shipped:(Error "the file is not embedded")
    "[typesafeai]\nenabled = false\n"
    "cannot be read: the file is not embedded"
;;

let test_lsp_servers_absent_is_empty () =
  match Runtime_toml.parse_string (lsp_probe_config "") with
  | Error errors -> failf "no [lsp] must parse: %s" (error_messages errors)
  | Ok config -> check int "no overrides" 0 (List.length config.Runtime_schema.lsp_servers)
;;

let test_lsp_servers_refuses_a_language_nobody_knows () =
  match Runtime_toml.parse_string (lsp_probe_config "[lsp.servers]\ncobol = [\"cobol-ls\"]\n") with
  | Ok _ -> fail "a language the client does not know must be refused at load"
  | Error errors ->
    check bool "the refusal names the key" true
      (List.exists (fun (e : Runtime_toml.parse_error) -> String.equal e.path "lsp.servers.cobol") errors)
;;

let test_lsp_servers_refuses_a_value_that_starts_nothing () =
  List.iter
    (fun (label, tail) ->
      match Runtime_toml.parse_string (lsp_probe_config tail) with
      | Ok _ -> failf "%s must be refused at load" label
      | Error errors ->
        check bool (label ^ " is refused at its own path") true
          (List.exists (fun (e : Runtime_toml.parse_error) -> String.equal e.path "lsp.servers.python") errors))
    [ ("an empty array", "[lsp.servers]\npython = []\n")
    ; ("a string", "[lsp.servers]\npython = \"pylsp\"\n")
    ; ("an array with a number", "[lsp.servers]\npython = [\"pylsp\", 3]\n")
    ]
;;

let test_lsp_servers_refuses_a_stray_lsp_key () =
  match Runtime_toml.parse_string (lsp_probe_config "[lsp]\nservers = {}\ntimeout = 3\n") with
  | Ok _ -> fail "a key under [lsp] other than servers must be refused"
  | Error errors ->
    check bool "the refusal names the stray key" true
      (List.exists (fun (e : Runtime_toml.parse_error) -> String.equal e.path "lsp.timeout") errors)
;;

let test_runtime_lsp_servers_answers_the_operator_then_the_table () =
  let seed = Filename.concat (repo_root ()) "config/runtime.toml" in
  let text = In_channel.with_open_bin seed In_channel.input_all in
  let path = Filename.temp_file "lsp_servers_" ".toml" in
  Out_channel.with_open_bin path (fun oc ->
    Out_channel.output_string oc
      (text ^ "\n[lsp.servers]\npython = [\"pylsp\"]\n"));
  match Runtime.init_default ~config_path:path with
  | Error msg -> failf "the seed config plus one override should init: %s" msg
  | Ok () ->
    let servers = Runtime.lsp_servers () in
    check (pair string (list string)) "the operator's command for python"
      ("pylsp", [ "pylsp" ])
      (servers Lsp_process_manager.Python);
    check (pair string (list string)) "the client's own table for ocaml"
      (Lsp_process_manager.command_of_language Lsp_process_manager.Ocaml)
      (servers Lsp_process_manager.Ocaml)
;;

(* Every binding the repo ships is one a turn can actually send.

   #36412 made a request with no reasoning control a refusal on a wire that
   turns reasoning on by itself, and #36424 gave a row a second way to answer
   (ride the provider's default on purpose). Neither touched config/runtime.toml,
   and nothing here asked the shipped rows the question: the refusal is a
   request-time verdict, not a load-time one, so a config that loads cleanly
   still had 21 of its 44 bindings refused -- the fleet default among them
   (#36430).

   The check is the one a turn makes. A binding that cannot be materialized is
   not this suite's subject and is skipped; every one that materializes must
   pass its own admission. *)
let test_every_shipped_binding_is_admissible () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  match Runtime_toml.parse_file path with
  | Error errors ->
    failf
      "repo runtime.toml should parse: %s"
      (String.concat "; "
         (List.map
            (fun (err : Runtime_toml.parse_error) ->
               Printf.sprintf "%s: %s" err.path err.message)
            errors))
  | Ok cfg ->
    let refused =
      List.filter_map
        (fun (binding : Runtime_schema.binding) ->
           match provider_config_for_binding cfg binding with
           | Error _ -> None
           | Ok provider_config ->
             (match
                Llm_provider.Provider_config.validate_reasoning_effort_request_typed
                  provider_config
              with
              | Ok () -> None
              | Error rejection ->
                Some
                  (Printf.sprintf
                     "%s.%s: %s"
                     binding.Runtime_schema.provider_id
                     binding.Runtime_schema.model_id
                     (Llm_provider.Provider_config
                      .reasoning_effort_request_rejection_to_message
                        rejection))))
        cfg.Runtime_schema.bindings
    in
    (match refused with
     | [] -> ()
     | refused ->
       failf
         "%d shipped binding(s) a turn cannot send:\n%s"
         (List.length refused)
         (String.concat "\n" refused))
;;

let scoped_account ~http =
  if http then "protocol = \"openai-compatible-http\"\nkind = \"openai_compat\"\nendpoint = \"http://127.0.0.1:1/v1\"\ncredentials = { type = \"inline\", value = \"fixture\" }"
  else "protocol = \"codex-app-server\"\ncommand = \"codex\"\naccount-home = \"/tmp/context-fixture-account\""
;;

let scoped_context_config ?(provider_context = "") ?(order_context = "")
    ?(model_context = "max-context = 272000") ?(http = false) () =
  let service, tools = if http then "scoped", "tools-support = false" else "codex", "" in
  Printf.sprintf
    {|[providers.scoped]
%s
%s
[runtime]
default = "main"
[runtime.orders.main]
%s
steps = [{ service = "%s", model = "scoped-context-fixture" }]
[runtime.services.%s.models.scoped-context-fixture]
%s
%s
[runtime.services.%s.models.scoped-context-fixture.capabilities]
supports-tool-choice = true
|}
    (scoped_account ~http) provider_context order_context service service model_context tools service
;;

let binding_table_scoped_config ?(provider_context = "") ?(binding_context = "")
    ?(model_context = "max-context = 272000") ?(http = false) () =
  Printf.sprintf
    {|[providers.scoped]
%s
%s
[models.shared]
api-name = "scoped-context-fixture"
%s
[models.shared.capabilities]
supports-tool-choice = true
[scoped.shared]
%s
[runtime]
default = "scoped.shared"
|}
    (scoped_account ~http) provider_context model_context binding_context
;;

let parse_scoped_context text =
  match Runtime_toml.parse_string text with
  | Ok config -> config
  | Error errors -> failf "scoped context parse: %s" (render_parse_errors errors)
;;

let materialize_scoped_context (config : Runtime_schema.config) =
  match Runtime_instance.of_binding config (List.hd config.bindings) with
  | Ok runtime -> runtime
  | Error reason -> failf "scoped context binding must materialize: %s"
      (Runtime_config_error.string_of_drop_reason reason)
;;

let scoped_context_runtime text = materialize_scoped_context (parse_scoped_context text)

(* The narrowest of the windows that the model's table, its account and the
   order state is the one that holds. *)
let test_the_narrowest_declared_context_reaches_admission () =
  List.iter (fun http ->
    List.iter (fun (provider_context, order_context, expected) ->
      let runtime = scoped_context_runtime
        (scoped_context_config ~http ~provider_context ~order_context ()) in
      check (option (pair int string)) "resolved scoped declaration"
        (Some (expected, "binding_override"))
        (Runtime_instance.resolve_max_context_of_runtime runtime
         |> Option.map (fun (tokens, source) -> tokens, Runtime_instance.max_context_source_to_string source));
      match runtime.execution with
      | Runtime_execution.Agent_core sealed ->
        let config = Masc_test_deps.api_config sealed in
        check (option int) "HTTP admission uses the same window" (Some expected) config.max_context;
        check (option int) "custom capability uses selected window, not the model's own" (Some expected)
          (Option.bind (Llm_provider.Provider_config.capabilities_for_config_model config)
             (fun caps -> caps.Llm_provider.Capabilities.max_context_tokens))
      | Runtime_execution.Codex_app_server _ -> ()
      | _ -> fail "unexpected fixture execution owner")
      ["", "", 272000;
       "max-context = 400000", "", 272000;
       "max-context = 128000", "", 128000;
       "max-context = 400000", "max-context = 100000", 100000;
       "max-context = 128000", "max-context = 200000", 128000])
    [false; true]
;;

let test_context_declaration_precedence_and_http_agreement () =
  List.iter (fun http ->
    List.iter (fun (provider_context, binding_context, expected, provenance) ->
      let runtime = scoped_context_runtime
        (binding_table_scoped_config ~http ~provider_context ~binding_context ()) in
      check (option (pair int string)) "resolved scoped declaration"
        (Some (expected, provenance))
        (Runtime_instance.resolve_max_context_of_runtime runtime
         |> Option.map (fun (tokens, source) -> tokens, Runtime_instance.max_context_source_to_string source));
      match runtime.execution with
      | Runtime_execution.Agent_core sealed ->
        let config = Masc_test_deps.api_config sealed in
        check (option int) "HTTP admission uses the same window" (Some expected) config.max_context;
        check (option int) "custom capability uses selected window, not model default" (Some expected)
          (Option.bind (Llm_provider.Provider_config.capabilities_for_config_model config)
             (fun caps -> caps.Llm_provider.Capabilities.max_context_tokens))
      | Runtime_execution.Codex_app_server _ -> ()
      | _ -> fail "unexpected fixture execution owner")
      ["", "", 272000, "override";
       "max-context = 400000", "", 400000, "provider_override";
       "max-context = 400000", "max-context = 1000000", 1000000, "binding_override";
       "max-context = 400000", "max-context = 128000", 128000, "binding_override"])
    [false; true]
;;

let context_account id extra = Printf.sprintf
  "[providers.%s]\nprotocol = \"codex-app-server\"\ncommand = \"codex\"\naccount-home = \"/tmp/shared-context-account\"\n%s\n" id extra
;;

(* One model, served by three accounts that each hold it to another window. *)
let check_three_windows (cfg : Runtime_schema.config) =
  let inventory = Runtime_wizard_inventory.to_json cfg |> Yojson.Safe.Util.member "runtimes" |> Yojson.Safe.Util.to_list in
  List.iter (fun (provider_id, expected) ->
    let binding = List.find (fun (binding : Runtime_schema.binding) -> binding.provider_id = provider_id) cfg.bindings in
    let runtime = match Runtime_instance.of_binding cfg binding with
      | Ok runtime -> runtime
      | Error reason -> failf "coexisting binding must materialize: %s"
          (Runtime_config_error.string_of_drop_reason reason) in
    check string "shared provider API model" "gpt-6.1-sol" runtime.model.api_name;
    let row = List.find (fun row -> Yojson.Safe.Util.(row |> member "provider_id" |> to_string) = provider_id) inventory in
    check int "wizard keeps the served binding declaration" expected
      Yojson.Safe.Util.(row |> member "max_context" |> to_int);
    check string "wizard reports the declaration scope"
      (Runtime_instance.resolve_max_context_of_runtime runtime |> Option.get |> snd |> Runtime_instance.max_context_source_to_string)
      Yojson.Safe.Util.(row |> member "max_context_source" |> to_string);
    check int "independent served window" expected (Runtime_instance.max_context_of_runtime runtime))
    ["standard", 272000; "medium", 400000; "large", 1000000]
;;

let test_same_model_context_windows_coexist () =
  let text = String.concat "\n"
    [context_account "standard" "max-context = 272000"; context_account "medium" "max-context = 400000";
     context_account "large" "";
     "[runtime]\ndefault = \"main\"";
     "[runtime.orders.main]\nsteps = [{ service = \"codex\", model = \"gpt-6.1-sol\" }]";
     "[runtime.services.codex]\naccounts = [\"standard\", \"medium\", \"large\"]";
     "[runtime.services.codex.models.\"gpt-6.1-sol\"]\nmax-context = 1000000"] in
  let cfg = match Runtime_toml.parse_string text with
    | Ok cfg -> cfg | Error errs -> failf "coexisting config: %s" (render_parse_errors errs) in
  check string "one model definition" "gpt-6.1-sol" (described_model_spec cfg).api_name;
  check_three_windows cfg
;;

(* The old tables: the window of the model's row, the account's over it, and the
   binding's over both. *)
let test_one_model_table_serves_three_context_windows () =
  let text = String.concat "\n"
    [context_account "standard" ""; context_account "medium" "max-context = 400000";
     context_account "large" "max-context = 400000";
     "[models.shared]\napi-name = \"gpt-6.1-sol\"\nmax-context = 272000";
     "[standard.shared]\n[medium.shared]\n[large.shared]\nmax-context = 1000000";
     "[runtime]\ndefault = \"standard.shared\""] in
  let cfg = match Runtime_toml.parse_string text with
    | Ok cfg -> cfg | Error errs -> failf "coexisting config: %s" (render_parse_errors errs) in
  check int "one model definition" 1 (List.length cfg.models);
  check_three_windows cfg
;;

let test_context_declarations_reject_nonpositive_and_wrong_type () =
  List.iter (fun value ->
    List.iter (fun provider ->
      let field = "max-context = " ^ value in
      let text = if provider then scoped_context_config ~provider_context:field ()
        else scoped_context_config ~order_context:field () in
      match Runtime_toml.parse_string text with
      | Error _ -> ()
      | Ok _ -> fail "invalid scoped max-context was accepted") [false; true])
    ["0"; "-1"; "\"400000\""; "400000.0"; "true"]
;;

let scoped_context_catalog =
  "[[models]]\nmodel_id = \"scoped-context-fixture\"\nprovider_name = \"scoped\"\nbase = \"openai_chat\"\nmax_context_tokens = 500000\n"
;;

let check_effective_window config ~declared ~effective ~provenance =
  let runtime = materialize_scoped_context config in
  let row = Yojson.Safe.Util.(Runtime_wizard_inventory.to_json config
    |> member "runtimes" |> index 0) in
  check int "the editing form keeps the declared value" declared
    Yojson.Safe.Util.(row |> member "max_context" |> to_int);
  check (option (pair int string)) "the runtime reports the effective value and its source"
    (Some (effective, provenance))
    (Runtime_instance.resolve_max_context_of_runtime runtime
     |> Option.map (fun (tokens, source) -> tokens, Runtime_instance.max_context_source_to_string source));
  check (option int) "HTTP admission agrees with runtime resolution" (Some effective)
    (agent_core_provider_config runtime).max_context
;;

let test_context_scopes_preserve_genuine_catalog_cap () =
  with_model_catalog_content scoped_context_catalog
    (fun () ->
      (* A direct caller can supply an OCaml record without the TOML parser.
         A malformed binding must not silently acquire the catalog window. *)
      let cfg = parse_scoped_context (scoped_context_config ~http:true ()) in
      let binding = List.hd cfg.bindings in
      List.iter (fun value ->
        match provider_config_for_binding cfg { binding with max_context = Some value } with
        | Error _ -> ()
        | Ok config ->
          failf "override %d reached admission with context %s" value
            (match Llm_provider.Provider_config.context_window config with
             | Some n -> string_of_int n
             | None -> "unknown"))
        [0; -1];
      List.iter (fun (model_context, provider_context, order_context, declared, effective, provenance) ->
        let config = parse_scoped_context
          (scoped_context_config ~http:true ~model_context ~provider_context ~order_context ()) in
        check_effective_window config ~declared ~effective ~provenance)
        [ "max-context = 272000", "", "", 272000, 272000, "binding_override"
        ; "max-context = 1000000", "", "", 1000000, 500000, "binding_override_clamped_by_capability"
        ; "max-context = 1000000", "max-context = 800000", "", 800000, 500000, "binding_override_clamped_by_capability"
        ; "max-context = 1000000", "", "max-context = 500000", 500000, 500000, "binding_override"
        ; "max-context = 1000000", "max-context = 800000", "max-context = 128000", 128000, 128000, "binding_override" ])
;;

(* The old tables tell which of the three places won, and the screen that edits
   them asks. *)
let test_binding_table_context_scopes_preserve_genuine_catalog_cap () =
  with_model_catalog_content scoped_context_catalog
    (fun () ->
      List.iter (fun (model_context, provider_context, binding_context, scope, declared, effective, provenance) ->
        let config = parse_scoped_context
          (binding_table_scoped_config ~http:true ~model_context ~provider_context ~binding_context ()) in
        let projection = match Runtime_config_models.of_config config with
          | Ok {bindings = [row]; _} -> row
          | Ok _ -> fail "expected one binding"
          | Error message -> fail message in
        check bool "config projection retains the winning declaration" true
          (projection.context = Some (scope, declared));
        check_effective_window config ~declared ~effective ~provenance)
        [ "max-context = 272000", "", "", Model, 272000, 272000, "override"
        ; "max-context = 1000000", "", "", Model, 1000000, 500000, "override_clamped_by_capability"
        ; "max-context = 272000", "max-context = 1000000", "", Provider, 1000000, 500000, "provider_override_clamped_by_capability"
        ; "max-context = 272000", "max-context = 400000", "max-context = 1000000", Binding, 1000000, 500000, "binding_override_clamped_by_capability"
        ; "max-context = 272000", "max-context = 400000", "max-context = 500000", Binding, 500000, 500000, "binding_override"
        ; "max-context = 272000", "max-context = 1000000", "max-context = 128000", Binding, 128000, 128000, "binding_override" ])
;;

let test_reselect_inherited_context () =
  let catalog = {|[[models]]
provider_name = "scoped"
model_id = "profile-model"
base = "anthropic"
|} in
  with_model_catalog_content catalog @@ fun () ->
  let config = parse_scoped_context {|
[providers.scoped]
protocol = "messages-http"
kind = "anthropic"
endpoint = "https://fixture.invalid"
[models.scoped-example]
api-name = "profile-model"
tools-support = true
streaming = true
[scoped.scoped-example]
max-context = 400000
|} in
  let runtime = materialize_scoped_context config in
  let limit = Runtime_instance.max_context_of_runtime runtime in
  check bool "the selected model inherits a smaller window" true (limit < 400000);
  let matches context =
    let json = `Assoc [
      "choice", `String "messages"; "provider_kind", `String "anthropic";
      "provider_id", `String "scoped"; "provider_display_name", `String "scoped";
      "provider_declared", `Bool true; "model_key", `String "example";
      "endpoint", `String "https://fixture.invalid"; "model", `String "profile-model";
      "max_context", `Int context; "tools", `Bool true; "streaming", `Bool true
    ] in
    let spec = match Result.bind (Runtime_setup_spec.of_json json)
      (fun spec -> Runtime_setup_spec.resolve_provider spec config.providers) with
      | Ok spec -> spec
      | Error e -> fail (Runtime_setup_spec.error_message e) in
    check string "reselects the existing binding" runtime.id (Runtime_setup_spec.render spec).runtime_id;
    Runtime_setup_spec.matches_existing_selection spec config
  in
  check bool "accept the materialized window" true (matches limit);
  check bool "reject an uncapped declaration as a different selection" false (matches 400000)
;;

let test_context_scope_survives_config_edit () =
  let text = scoped_context_config ~provider_context:"max-context = 200000"
      ~order_context:"max-context = 128000" () in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore snapshot) (fun () ->
    with_temp_runtime_toml text (fun path ->
      (match Runtime.edit_config_text ~runtime_config_path:path (fun current ->
         current ^ "\n[tui]\ntheme = \"gruvbox-dark\"\n") with
       | Ok _ -> () | Error detail -> failf "scoped config edit: %s" detail);
      let runtime = scoped_context_runtime (Fs_compat.load_file path) in
      check (option int) "provider declaration survives saving" (Some 200000) runtime.provider.max_context;
      check (option int) "order declaration survives saving" (Some 128000) runtime.binding.max_context;
      check int "saved resolution remains scoped" 128000 (Runtime_instance.max_context_of_runtime runtime)))
;;

let test_api_concurrency_save_updates_shared_allowance () =
  with_config_save_model_catalog @@ fun () ->
  let original = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore original) @@ fun () ->
  let content = {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[models.sample]
api-name = "sample"
max-context = 1024
[models.lane]
api-name = "lane"
max-context = 1024
[models.dormant]
api-name = "dormant"
max-context = 1024
[local.sample]
max-concurrent = 8 # shared
[local.lane]
max-concurrent = 8
[local.dormant]
[runtime]
default = "local.sample"
|} in
  with_temp_runtime_toml content @@ fun path ->
  (match Runtime.init_default ~config_path:path with
   | Ok () -> () | Error detail -> failf "fixture setup: %s" detail);
  let expected_source_revision = Runtime.config_source_revision_to_string
      (Runtime.config_observation ~path content).source_revision in
  let save max_concurrent =
    Runtime.set_api_concurrency_if_revision ~runtime_config_path:path ~runtime_id:"local.sample"
      ~max_concurrent ~expected_source_revision () in
  (match save 4 with
   | Ok _ -> ()
   | Error (Runtime.Config_edit_failed detail) -> failf "concurrency save: %s" detail
   | Error (Runtime.Config_source_conflict _) -> fail "fresh revision conflicted");
  let after = Fs_compat.load_file path in
  check bool "keeps comment" true
    (String_util.contains_substring after "max-concurrent = 4 # shared");
  let binding_limit key =
    match Runtime.get_runtime_by_id key with
    | None -> failf "missing runtime %s" key
    | Some runtime -> runtime.Runtime_instance.binding.max_concurrent in
  check (option int) "selected binding" (Some 4) (binding_limit "local.sample");
  check (option int) "other capped binding" (Some 4) (binding_limit "local.lane");
  check (option int) "uncapped binding" None (binding_limit "local.dormant");
  (match save 6 with
   | Error (Runtime.Config_source_conflict _) -> ()
   | Error (Runtime.Config_edit_failed _) | Ok _ -> fail "a stale save must conflict");
  check string "conflict preserves source" after (Fs_compat.load_file path)
;;

let test_runtime_save_refuses_invalid_stream_timeouts () =
  let source = scoped_context_config ~provider_context:"max-context = 400000" () in
  with_temp_runtime_toml source (fun path ->
    let revision = Runtime.config_observation ~path source in
    let save = Runtime.save_config_text_if_current ~runtime_config_path:path
        ~expected_source_path:path
        ~expected_source_revision:(Runtime.config_source_revision_to_string revision.source_revision)
    in
    List.iter (fun timeout ->
      let candidate = source ^ "\n[turn]\n" ^ timeout ^ "\n" in
      check bool "preview refuses" true
        (Result.is_error (Runtime.validate_config_text ~runtime_config_path:path candidate));
      (match save candidate with
       | Error (Runtime.Config_edit_failed _) -> ()
       | Error (Runtime.Config_source_conflict _) | Ok _ -> fail "invalid timeouts reached the writer");
      check string "source survives refusal" source (Fs_compat.load_file path))
      [ "first_event_timeout_sec = 1801\nprovider_call_deadline_sec = 1800";
        {|first_event_timeout_sec = "1801"|};
        "provider_call_deadline_sec = 0" ])
;;

let test_browser_config_publication_follows_visible_file () =
  with_config_save_model_catalog @@ fun () ->
  let saved_state = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore saved_state) @@ fun () ->
  let content enabled = Printf.sprintf {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "local", model = "sample" }]
[runtime.services.local.models.sample]
max-context = 1024
tools-support = false
[browser.live.ego]
command = "/fixture/ego-browser"
space = { name = "fixture", profile = "fixture-profile" }
[machines.msx]
enabled = %b
[machines.dos]
enabled = %b
|} enabled enabled in
  let on = content true and off = content false in
  let expected text = match Runtime_toml.parse_string text with
    | Ok config -> config
    | Error errors -> failf "browser fixture: %s" (render_parse_errors errors) in
  let check_published label text =
    check bool label true (match Runtime.browser_configuration (), Runtime.machine_configuration () with
      | Some browser, Some machines ->
        let expected = expected text in
        Browser_configuration.equal expected.Runtime_schema.browser browser
        && Machine_configuration.equal expected.machines machines
      | None, _ | _, None -> false) in
  with_temp_runtime_toml on (fun path ->
    (match Runtime.init_default ~config_path:path with
     | Ok () -> () | Error detail -> failf "browser boot: %s" detail);
    check_published "boot publishes browser settings from the same parsed file" on;
    let on_state = Runtime.For_testing.snapshot () in
    let revision = Runtime.config_source_revision_to_string
      (Runtime.config_observation ~path on).source_revision in
    (match Runtime.save_config_text_if_current ~runtime_config_path:path ~expected_source_path:path
        ~expected_source_revision:revision off with
     | Ok _ -> () | Error _ -> fail "fresh Browser save refused");
    check_published "visible save publishes off with retained paths" off;
    check string "same off bytes on disk" off (Fs_compat.load_file path);
    (match Runtime.save_config_text_if_current ~runtime_config_path:path ~expected_source_path:path
        ~expected_source_revision:revision on with
     | Error (Runtime.Config_source_conflict _) -> ()
     | Ok _ | Error (Runtime.Config_edit_failed _) -> fail "stale Browser save must conflict");
    check_published "conflict preserves published activity" off;
    let malformed = off ^ "\n[browser]\nunknown = '/fixture/other'\n" in
    check bool "an unsupported browser setting is rejected before saving" true
      (Result.is_error (Runtime.save_config_text ~runtime_config_path:path malformed));
    check string "invalid browser configuration leaves file intact" off (Fs_compat.load_file path);
    check_published "invalid save leaves published activity intact" off;
    let directory = path ^ ".directory" in
    Unix.mkdir directory 0o700;
    Fun.protect ~finally:(fun () -> Unix.rmdir directory) (fun () ->
      check bool "write failure is reported" true
        (Result.is_error (Runtime.save_config_text ~runtime_config_path:directory on)));
    check_published "pre-rename failure leaves activity intact" off;
    (match Runtime.For_testing.save_config_text_with_sync_parent ~runtime_config_path:path
        ~sync_parent:(fun _ -> raise (Unix.Unix_error (Unix.EIO, "fsync", "browser fixture"))) on with
     | Ok { durability = Runtime.Durability_unconfirmed _; _ } -> ()
     | Ok _ -> fail "injected directory sync failure must be unconfirmed"
     | Error detail -> failf "visible rename must publish despite sync failure: %s" detail);
    check_published "after-rename uncertainty follows visible new activity" on;
    check string "uncertain durability still has the new visible file" on (Fs_compat.load_file path);
    (match Runtime.save_config_text ~runtime_config_path:path off with
     | Ok _ -> () | Error detail -> failf "second Browser save: %s" detail);
    Runtime.For_testing.restore on_state;
    check_published "snapshot restore includes Browser state" on;
    (match Runtime.init_default ~config_path:path with
     | Ok () -> () | Error detail -> failf "Browser reload: %s" detail);
    check_published "restart loads saved off instead of restored old state" off)
;;

let test_wizard_provider_models_share_catalog_authority () =
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () -> Llm_provider.Catalog_snapshot.publish previous) (fun () ->
    let rows provider = match Runtime_wizard_inventory.provider_model_rows provider with
      | Ok value -> Yojson.Safe.Util.to_list value
      | Error detail -> failf "wizard model inventory: %s" detail in
    let model_id row = Yojson.Safe.Util.(row |> member "id" |> to_string) in
    let native = rows "claude" in
    check bool "Claude wizard cannot offer a foreign bare GPT model" false
      (List.exists (fun row -> model_id row = "gpt-6.2-sol") native);
    (match List.find_opt (fun row -> model_id row = "claude-fable-5") native with
     | None -> fail "native Claude model must be offerable from its bare row"
     | Some row ->
       check int "wizard pins the declared native context" 1000000
         Yojson.Safe.Util.(row |> member "max_context" |> to_int));
    let proxy = rows "deepseek-anthropic" in
    check bool "proxy must not offer bare Claude identities" false
      (List.exists (fun row -> model_id row = "claude-fable-5") proxy);
    check bool "proxy retains its scoped DeepSeek model" true
      (List.exists (fun row -> model_id row = "deepseek-v4-pro") proxy))
;;

let loaded_runtime runtimes runtime_id =
  match
    List.find_opt
      (fun (runtime : Runtime_instance.t) -> String.equal runtime.id runtime_id)
      runtimes
  with
  | Some runtime -> runtime
  | None -> failf "%s must load as a binding" runtime_id
;;

let exact_reads = list (testable (Fmt.of_to_string Runtime_exact_reads.key) ( = ))

let unstated_exact_reads runtime =
  match Runtime_exact_reads.parse runtime with
  | Ok (_ : Runtime_exact_reads.stated) -> []
  | Error (first, rest) -> first :: rest
;;

let require_left_out snapshot target_id =
  (match Exact_output.admit_target_ref snapshot target_id with
   | Error (Exact_output.Target_not_in_catalog target) ->
     check string "the left-out binding is the one named" target_id target
   | Error _ -> failf "%s must be left out as not in the catalog" target_id
   | Ok _ -> failf "%s leaves an exact read unstated and must not be an exact slot" target_id);
  match
    List.find_map
      (fun (binding : Exact_output.rejected_target_binding) ->
         if String.equal binding.target_ref target_id then Some binding.component else None)
      (Exact_output.resolver_rejected_target_bindings snapshot)
  with
  | Some Exact_output.Target_model -> ()
  | Some Exact_output.Target_provider ->
    failf "%s must be rejected for its model, not its provider" target_id
  | None -> failf "%s must be recorded as a rejected binding" target_id
;;

let require_provider_preset_only ~wire ~provider_id ~model_id =
  match
    Llm_provider.Capabilities.request_policy_catalog_answer
      (Llm_provider.Capabilities.resolve_snapshot_request_policy
         ~snapshot:(Llm_provider.Catalog_snapshot.current ())
         ~wire ~provider_id ~model_id)
  with
  | Llm_provider.Capabilities.Provider_preset _ -> ()
  | Llm_provider.Capabilities.Model_row _ | Llm_provider.Capabilities.No_catalog_answer ->
    failf "only the %s provider preset answers for %s" provider_id model_id
;;

(* A Tinker sampler checkpoint has no catalog row; only its provider has one.
   A binding whose runtime.toml states the five reads an exact
   slot needs is an exact slot that answers with what it states. One that
   leaves a read unstated is left out, and the reads it leaves are named; the
   provider preset does not stand in for one. Each read is left out once on
   its own: the output ceiling on the Anthropic wire, whose preset answers one
   of its own, and the three other table keys on Tinker. The window is not one
   of them, because a step whose model states none is refused at load. A
   binding with no capabilities table states none of the four the table holds,
   on the Anthropic wire as well, where the adapter fills the binding's
   capability override from the preset. *)
let test_a_rowless_model_is_an_exact_slot_only_when_runtime_toml_states_every_exact_read () =
  let checkpoints = [ "declared"; "no-ladder"; "no-json"; "no-schema"; "tableless" ] in
  let messages_probes = [ "messages-no-ceiling"; "messages-tableless" ] in
  let steps service models =
    String.concat ""
      (List.map (Printf.sprintf "  { service = %S, model = %S },\n" service) models)
  in
  let runtime_toml =
    Printf.sprintf
      {|[providers.tinker]
protocol = "openai-compatible-http"
endpoint = "https://tinker.example/v1"

[providers.deepseek-anthropic]
protocol = "messages-http"
endpoint = "https://api.deepseek.com/anthropic"

[runtime]
default = "main"

[runtime.orders.main]
steps = [
%s%s]

[runtime.services.tinker.models.declared]
max-context = 262144
tools-support = false

[runtime.services.tinker.models.declared.capabilities]
accepted-reasoning-efforts = ["low", "high"]
supports-response-format-json = false
supports-structured-output = false
max-output-tokens = 32768

[runtime.services.tinker.models.no-ladder]
max-context = 262144
tools-support = false

[runtime.services.tinker.models.no-ladder.capabilities]
supports-response-format-json = false
supports-structured-output = false
max-output-tokens = 32768

[runtime.services.tinker.models.no-json]
max-context = 262144
tools-support = false

[runtime.services.tinker.models.no-json.capabilities]
accepted-reasoning-efforts = ["low", "high"]
supports-structured-output = false
max-output-tokens = 32768

[runtime.services.tinker.models.no-schema]
max-context = 262144
tools-support = false

[runtime.services.tinker.models.no-schema.capabilities]
accepted-reasoning-efforts = ["low", "high"]
supports-response-format-json = false
max-output-tokens = 32768

[runtime.services.tinker.models.tableless]
max-context = 262144
tools-support = false

[runtime.services.deepseek-anthropic.models.messages-no-ceiling]
max-context = 131072
tools-support = false

[runtime.services.deepseek-anthropic.models.messages-no-ceiling.capabilities]
accepted-reasoning-efforts = ["low", "high"]
supports-response-format-json = false
supports-structured-output = false

[runtime.services.deepseek-anthropic.models.messages-tableless]
max-context = 131072
tools-support = false
|}
      (steps "tinker" checkpoints)
      (steps "deepseek-anthropic" messages_probes)
  in
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () -> Llm_provider.Catalog_snapshot.publish previous)
  @@ fun () ->
  (* The embedded catalog: a tinker provider row and no checkpoint row, so
     only the provider's openai_chat preset answers. That preset has no
     window and turns JSON mode, native schema, image and multimodal input
     on. The deepseek-anthropic provider row answers the probe models the
     same way, with its anthropic preset. *)
  Llm_provider.Catalog_snapshot.reset ();
  List.iter
    (fun model_id ->
      require_provider_preset_only ~wire:Llm_provider.Provider_kind.OpenAI_compat
        ~provider_id:"tinker" ~model_id)
    checkpoints;
  List.iter
    (fun model_id ->
      require_provider_preset_only ~wire:Llm_provider.Provider_kind.Anthropic
        ~provider_id:"deepseek-anthropic" ~model_id)
    messages_probes;
  with_temp_runtime_toml runtime_toml @@ fun path ->
  let label = "rowless checkpoint" in
  let runtimes = with_config_runtimes ~label path Fun.id in
  let loaded = loaded_runtime runtimes in
  let unstated runtime_id = unstated_exact_reads (loaded runtime_id) in
  check exact_reads "the declared binding states every exact read" []
    (unstated "tinker.declared");
  check exact_reads "a binding with no effort ladder leaves only the ladder unstated"
    [ Runtime_exact_reads.Reasoning_effort_ladder ]
    (unstated "tinker.no-ladder");
  check exact_reads "a binding with no JSON mode leaves only JSON mode unstated"
    [ Runtime_exact_reads.Json_mode ]
    (unstated "tinker.no-json");
  check exact_reads "a binding with no native schema leaves only native schema unstated"
    [ Runtime_exact_reads.Native_schema ]
    (unstated "tinker.no-schema");
  check exact_reads "a binding with no table leaves the four table keys unstated"
    [ Runtime_exact_reads.Reasoning_effort_ladder
    ; Runtime_exact_reads.Json_mode
    ; Runtime_exact_reads.Native_schema
    ; Runtime_exact_reads.Output_ceiling
    ]
    (unstated "tinker.tableless");
  (* What makes the ceiling case worth asking: the anthropic preset answers
     an output ceiling for a model that states none. *)
  (match
     (agent_core_provider_config (loaded "deepseek-anthropic.messages-no-ceiling"))
       .Llm_provider.Provider_config.model_capabilities_override
   with
   | Some { Llm_provider.Capabilities.max_output_tokens = Some (_ : int); _ } -> ()
   | Some { Llm_provider.Capabilities.max_output_tokens = None; _ } | None ->
     fail "the anthropic preset answers the output ceiling of the binding that states none");
  check exact_reads "an output ceiling only the preset answers is not stated"
    [ Runtime_exact_reads.Output_ceiling ]
    (unstated "deepseek-anthropic.messages-no-ceiling");
  (* What makes the Anthropic case worth asking: the binding's capability
     override is there although its model states nothing. *)
  (match
     (agent_core_provider_config (loaded "deepseek-anthropic.messages-tableless"))
       .Llm_provider.Provider_config.model_capabilities_override
   with
   | Some (_ : Llm_provider.Capabilities.capabilities) -> ()
   | None -> fail "the Anthropic wire fills the table-less binding's capability override");
  let snapshot = snapshot_of_config ~label path in
  (match Exact_output.admit_target_ref snapshot "tinker.declared" with
   | Error _ -> fail "a binding that states every exact read must be an exact slot"
   | Ok admitted ->
     let capabilities = (Exact_output.projection_target admitted).capabilities in
     check (option int) "the slot answers with the stated window" (Some 262144)
       capabilities.max_context_tokens;
     check (option (list string)) "the slot answers with the stated effort ladder"
       (Some [ "low"; "high" ])
       (Option.map
          (List.map Llm_provider.Reasoning_effort.to_string)
          capabilities.accepted_reasoning_efforts);
     check (option int) "the slot answers with the stated output ceiling" (Some 32768)
       capabilities.max_output_tokens;
     check bool "the stated JSON mode overrides the preset" false
       capabilities.supports_response_format_json;
     check bool "the stated native schema overrides the preset" false
       capabilities.supports_structured_output;
     check bool "unwritten image input stays off over the preset" false
       capabilities.supports_image_input;
     check bool "unwritten multimodal input stays off over the preset" false
       capabilities.supports_multimodal_inputs);
  let require_left_out = require_left_out snapshot in
  require_left_out "tinker.no-ladder";
  require_left_out "tinker.no-json";
  require_left_out "tinker.no-schema";
  require_left_out "tinker.tableless";
  require_left_out "deepseek-anthropic.messages-no-ceiling";
  require_left_out "deepseek-anthropic.messages-tableless"
;;

(* The fifth read. Only a binding table can leave the window out, and there the
   anthropic preset answers one of its own (200,000), which does not count as
   stated. *)
let test_a_window_only_a_preset_answers_is_not_an_exact_read () =
  let runtime_toml =
    {|[providers.deepseek-anthropic]
protocol = "messages-http"
endpoint = "https://api.deepseek.com/anthropic"

[models.messages-unwindowed]
api-name = "messages-rowless-probe"

[models.messages-unwindowed.capabilities]
accepted-reasoning-efforts = ["low", "high"]
supports-response-format-json = false
supports-structured-output = false
max-output-tokens = 32768

[deepseek-anthropic.messages-unwindowed]

[runtime]
default = "deepseek-anthropic.messages-unwindowed"
|}
  in
  let unwindowed = "deepseek-anthropic.messages-unwindowed" in
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () -> Llm_provider.Catalog_snapshot.publish previous)
  @@ fun () ->
  Llm_provider.Catalog_snapshot.reset ();
  require_provider_preset_only ~wire:Llm_provider.Provider_kind.Anthropic
    ~provider_id:"deepseek-anthropic" ~model_id:"messages-rowless-probe";
  with_temp_runtime_toml runtime_toml @@ fun path ->
  let label = "unwindowed rowless model" in
  let runtime = loaded_runtime (with_config_runtimes ~label path Fun.id) unwindowed in
  (match Runtime_instance.resolve_max_context_of_runtime runtime with
   | Some (200_000, Runtime_instance.Capability) -> ()
   | Some _ | None -> fail "only the anthropic preset answers the unwindowed window, with 200,000");
  check exact_reads "a window only the preset answers is not stated"
    [ Runtime_exact_reads.Context_window ]
    (unstated_exact_reads runtime);
  require_left_out (snapshot_of_config ~label path) unwindowed
;;

type materialized_catalog_fact = Context_window | Price_row

let test_runtime_selection_owns_catalog ~initially_known ~fact () =
  let module Catalog = Llm_provider.Model_catalog in
  let module Config = Llm_provider.Provider_config in
  let catalog ~known ~scale =
    let row = if known then Printf.sprintf {|
[[models]]
model_id = "selection-model"
provider_name = "selection-provider"
base = "openai_chat"
max_context_tokens = %d
input_per_million = %.1f
output_per_million = %.1f
|} (if scale = 1.0 then 4096 else 8192) scale (2.0 *. scale) else "" in
    match Catalog.of_toml_string ~source:"runtime selection fixture" ({|
[[providers]]
id = "selection-provider"
kind = "openai_compat"
base_url = "https://selection.invalid/v1"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"
|} ^ row) with
    | Ok catalog -> catalog | Error detail -> fail detail in
  let runtime = match Runtime_toml.parse_string {|
[providers.selection-provider]
protocol = "openai-compatible-http"
endpoint = "https://selection.invalid/v1"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "selection-provider", model = "selection-model" }]
|} with
    | Ok runtime -> runtime
    | Error _ -> fail "runtime selection fixture must parse" in
  let binding = match runtime.Runtime_schema.bindings with
    | [binding] -> binding | _ -> fail "one runtime binding required" in
  let select () = match Runtime_instance.of_binding runtime binding with
    | Ok selected -> selected | Error _ -> fail "runtime binding must materialize" in
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () -> Llm_provider.Catalog_snapshot.publish previous)
    (fun () ->
      (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some ((catalog ~known:initially_known ~scale:1.0))) ~providers:(None)));
      let selected = select () in
      (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some ((catalog ~known:true ~scale:10.0))) ~providers:(None)));
      let fresh = select () in
      match fact with
      | Context_window ->
        let context runtime = Runtime_instance.resolve_max_context_of_runtime runtime
          |> Option.map fst in
        check (option int) "existing runtime retains selected context or its absence"
          (if initially_known then Some 4096 else None) (context selected);
        check (option int) "new runtime sees replacement context" (Some 8192) (context fresh)
      | Price_row ->
        let input_price runtime =
          let config = agent_core_provider_config runtime in
          Llm_provider.Pricing.pricing_for_model (Config.pricing_source config) config.model_id
          |> Option.map (fun price -> price.Llm_provider.Pricing.input_per_million) in
        check (option (float 1e-9)) "existing runtime retains selected rates or their absence"
          (if initially_known then Some 1.0 else None) (input_price selected);
        check (option (float 1e-9)) "new runtime sees replacement rates" (Some 10.0) (input_price fresh))

;;

let test_repo_runtime_toml_codex_and_kimi_acp_vision_declarations () =
  let path = Filename.concat (repo_root ()) "config/runtime.toml" in
  let schema =
    match Runtime_toml.parse_file path with
    | Ok cfg -> cfg
    | Error errs ->
      failf "config/runtime.toml failed to parse: %s"
        (String.concat "; "
           (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
  in
  List.iter
    (fun model_id ->
       match
         List.find_opt
           (fun (m : Runtime_schema.model_spec) -> String.equal m.id model_id)
           schema.Runtime_schema.models
       with
       | None -> failf "missing [models.%s] in config/runtime.toml" model_id
       | Some model ->
         let img =
           Option.bind model.Runtime_schema.capabilities (fun c -> c.supports_image_input)
         in
         check (option bool)
           (Printf.sprintf "config/runtime.toml [models.%s] supports-image-input=true" model_id)
           (Some true)
           img)
    [ "codex-gpt-6-2-sol"
    ; "acp-kimi-k3-2-flash"
    ; "acp-kimi-k3"
    ; "acp-kimi-k3-256k"
    ; "acp-kimi-for-coding"
    ; "acp-kimi-for-coding-highspeed"
    ]
;;

let () =
  run "runtime_config_validity"
    [ ( "materialized catalog selection",
        [ test_case "selected context survives catalog replacement" `Quick
            (test_runtime_selection_owns_catalog ~initially_known:true ~fact:Context_window);
          test_case "selected context absence survives catalog replacement" `Quick
            (test_runtime_selection_owns_catalog ~initially_known:false ~fact:Context_window);
          test_case "selected price survives catalog replacement" `Quick
            (test_runtime_selection_owns_catalog ~initially_known:true ~fact:Price_row);
          test_case "selected price absence survives catalog replacement" `Quick
            (test_runtime_selection_owns_catalog ~initially_known:false ~fact:Price_row) ] );
      ( "runtime TOML gate",
        [ test_case "runtime preview and save reject invalid stream timeouts" `Quick
            test_runtime_save_refuses_invalid_stream_timeouts;
          test_case "Browser settings and machine activity follow the visible config across save failure and reload" `Quick
            test_browser_config_publication_follows_visible_file;
          test_case "API concurrency updates capped peers at one revision" `Quick
            test_api_concurrency_save_updates_shared_allowance;
          test_case "same model serves three context windows concurrently" `Quick
            test_same_model_context_windows_coexist;
          test_case "one model table serves three context windows concurrently" `Quick
            test_one_model_table_serves_three_context_windows;
          test_case "the narrowest declared context reaches admission" `Quick
            test_the_narrowest_declared_context_reaches_admission;
          test_case "context declarations resolve by deployment scope" `Quick
            test_context_declaration_precedence_and_http_agreement;
          test_case "scoped context declarations reject invalid values" `Quick
            test_context_declarations_reject_nonpositive_and_wrong_type;
          test_case "scoped declarations retain real catalog context caps" `Quick
            test_context_scopes_preserve_genuine_catalog_cap;
          test_case "binding table declarations retain real catalog context caps" `Quick
            test_binding_table_context_scopes_preserve_genuine_catalog_cap;
          test_case "named selections inherit the same model context as execution" `Quick
            test_reselect_inherited_context;
          test_case "scoped context declarations survive config edits" `Quick
            test_context_scope_survives_config_edit;
          test_case "runtime.json is not a repo config source" `Quick
            test_runtime_json_not_in_repo_config;
          test_case "every shipped binding is admissible" `Quick
            test_every_shipped_binding_is_admissible;
          test_case "codex app-server is a distinct turn runtime" `Quick
            test_codex_app_server_materializes_as_turn_runtime;
          test_case "codex app-server rejects declared credentials" `Quick
            test_codex_app_server_rejects_declared_credentials;
          test_case "a file credential path expands a leading ~/" `Quick
            test_file_credential_path_expands_home;
          test_case "acp options are protocol-scoped" `Quick
            test_acp_options_are_protocol_scoped;
          test_case "acp loads without timeout keys" `Quick
            test_acp_loads_without_timeout_keys;
          test_case "acp refuses timeout keys" `Quick test_acp_refuses_timeout_keys;
          test_case "deployment AGENT_CORE catalog covers live RunPod MTP runtime" `Quick
            test_deployment_agent_core_model_catalog_covers_live_runpod_mtp;
          test_case
            "deployment AGENT_CORE catalog covers GLM typed streaming reasoning"
            `Quick
            test_deployment_agent_core_model_catalog_covers_glm_streaming_reasoning;
          test_case
            "deployment AGENT_CORE catalog covers live RunPod RTX A6000 Gemma runtime"
            `Quick test_deployment_agent_core_model_catalog_covers_live_runpod_rtxa6000_gemma;
          test_case
            "deployment AGENT_CORE catalog covers local Gemma4 E2B QAT runtime"
            `Quick test_deployment_agent_core_model_catalog_covers_local_gemma4_e2b_qat;
          test_case
            "deployment AGENT_CORE catalog preserves typed thinking/replay axes"
            `Quick test_deployment_agent_core_model_catalog_preserve_axes_resolve;
          test_case
            "repo runtime bindings resolve through AGENT_CORE provider configs"
            `Quick test_repo_runtime_bindings_resolve_through_agent_core_provider_config;
          test_case "OpenRouter seed runtimes are dispatchable"
            `Quick test_openrouter_seed_runtimes_are_dispatchable;
          test_case "repo DeepSeek seed encodes thinking without an effort override"
            `Quick test_repo_deepseek_thinking_request;
          test_case "repo DeepSeek V4.1 Flash 1214 seed bindings are dispatchable"
            `Quick test_repo_deepseek_1214_seed_bindings_are_dispatchable;
          test_case "repo DeepSeek no-thinking seed requests reasoning_effort none"
            `Quick test_repo_deepseek_nothinking_binding_requests_no_reasoning;
          test_case "unset thinking preserves provider defaults and explicit disable"
            `Quick test_unset_thinking_does_not_disable_reasoning_model;
          test_case "Nemotron seed uses declared boolean thinking" `Quick
            test_nemotron_seed_uses_declared_boolean_thinking;
          test_case
            "deployment AGENT_CORE catalog modality priority strings resolve"
            `Quick test_deployment_agent_core_model_catalog_modality_priorities_resolve;
          test_case "exact-output lane config is ordered and rejects duplicates" `Quick
            test_exact_output_lane_config_is_ordered_and_rejects_duplicates
        ; test_case "off exact lanes retain unavailable candidates" `Quick test_off_exact_lanes_retain_unavailable_candidates
        ; test_case "exact lane activity preserves settings and required lanes" `Quick test_exact_lane_activity_preserves_configuration;
          test_case "exact-output lane slots mix kinds in order" `Quick
            test_exact_output_lane_slots_mix_kinds_in_order;
          test_case "exact-output lane rejects unknown keys" `Quick
            test_exact_output_lane_rejects_unknown_key;
          test_case "exact-output lane rejects unknown lane ids" `Quick
            test_exact_output_lane_rejects_unknown_lane_id;
          test_case "a runtime.toml with the Slack poll keys loads" `Quick
            test_a_runtime_toml_with_the_slack_poll_keys_loads;
          test_case "add-on exact-output lanes load with built-in rules" `Quick
            test_addon_exact_output_lanes_load_with_builtin_rules;
          test_case "Curator models use the actual Addon installation" `Quick
            test_curator_models_belong_to_the_actual_installation;
          test_case "add-on exact-output lane tables are refused where wrong" `Quick
            test_addon_exact_output_lane_tables_are_refused_where_wrong;
          test_case "lane rejects unknown keys" `Quick
            test_lane_rejects_unknown_key;
          test_case "lane order parsing and strict rejection" `Quick
            test_lane_order_parsing_and_rejection;
          test_case "model rejects unknown keys" `Quick
            test_model_rejects_unknown_key;
          test_case "repo runtime.toml loads through runtime parser" `Quick
            test_repo_runtime_toml_loads;
          test_case "repo runtime.toml vendor SSOT alignment" `Quick
            test_repo_runtime_toml_vendor_ssot_alignment;
          test_case "repo runtime.toml names the Ollama addresses" `Quick
            test_repo_runtime_toml_names_the_ollama_addresses;
          test_case "seed Codex profiles preserve advertised efforts" `Quick
            test_seed_codex_profiles_preserve_advertised_efforts;
          test_case "seed capability keys the catalog row decides agree with it" `Quick
            test_seed_catalog_decided_capability_keys_agree_with_the_catalog;
          test_case "kimi-for-coding declares the reasoning it returns" `Quick
            test_kimi_for_coding_declares_the_reasoning_it_returns;
          test_case "repo-runtime-toml-declares-no-clamped-max-context" `Quick
            test_repo_runtime_toml_declares_no_clamped_max_context;
          test_case "self-hosted server templates resolve when enabled" `Quick
            test_self_hosted_templates_resolve_when_enabled;
          test_case "tinker template binds the catalog row" `Quick
            test_tinker_template_binds_the_catalog_row;
          test_case "official-client declarations load" `Quick
            test_official_client_declarations_load;
          test_case
            "deployment exact-output catalog admits repo seed lanes"
            `Quick
            test_deployment_exact_output_catalog_admits_seed_lanes;
          test_case
            "removed [runtime].structured_judge key is unknown"
            `Quick test_structured_judge_runtime_key_is_rejected;
          test_case
            "raw saves commit exact state and refuse stale editor revisions"
            `Quick test_save_config_text_commits_exact_registry_with_runtime_state;
          test_case
            "web_search TOML keys resolve through the declarative catalog"
            `Quick test_toml_catalog_resolves_web_search_keys;
          test_case "web_search is a reserved runtime TOML namespace" `Quick
            test_runtime_toml_reserves_web_search_namespace;
          test_case "runtime table rejects unknown keys" `Quick
            test_runtime_toml_rejects_unknown_runtime_key;
          test_case "runtime table allows profile tables" `Quick
            test_runtime_toml_allows_runtime_profile_tables;
          test_case "runtime table rejects removed media_failover" `Quick
            test_runtime_toml_rejects_removed_media_failover;
          test_case "runtime table parses optional [runtime.media]" `Quick
            test_runtime_toml_parses_optional_media_table;
          test_case
            "runtime capability gate uses provider-qualified AGENT_CORE catalog rows"
            `Quick test_runtime_capability_gate_uses_provider_qualified_catalog;
          test_case
            "gemini provider resolves capabilities under its own label"
            `Quick test_gemini_provider_resolves_capabilities_under_its_own_label;
          test_case
            "anthropic runtime replays only the latest turn's tool loop"
            `Quick test_anthropic_runtime_replays_only_the_latest_turn_tool_loop;
          test_case
            "anthropic catalog row's own replay stays authoritative"
            `Quick test_anthropic_catalog_row_replay_stays_authoritative;
          test_case
            "operator-own anthropic policy admits explicit thinking"
            `Quick test_operator_own_anthropic_policy_admits_explicit_thinking;
          test_case
            "operator-own anthropic without policy still refuses explicit thinking"
            `Quick test_operator_own_anthropic_without_policy_still_refuses_explicit_thinking;
          test_case
            "operator-own anthropic policy restatement is refused"
            `Quick test_operator_own_anthropic_policy_restatement_is_refused;
          test_case
            "anthropic thinking control on a foreign wire is refused"
            `Quick test_anthropic_thinking_control_on_foreign_wire_is_refused;
          test_case
            "anthropic thinking control rejects an unknown value"
            `Quick test_anthropic_thinking_control_rejects_unknown_value;
          test_case
            "operator-own anthropic policy admitted without a catalog policy"
            `Quick test_operator_own_anthropic_policy_admitted_without_a_catalog_policy;
          test_case
            "anthropic thinking control accepts both spellings"
            `Quick test_anthropic_thinking_control_accepts_both_spellings;
          test_case
            "anthropic thinking control on an official client is refused"
            `Quick test_anthropic_thinking_control_on_official_client_is_refused;
          test_case "runtime locality uses provider schema" `Quick
            test_runtime_locality_uses_provider_schema;
          test_case
            "runtime capability gate reports missing catalog models"
            `Quick test_runtime_capability_gate_reports_missing_catalog_models;
          test_case "assignment-only catalog gap isolates requests and recovers" `Quick
            test_degraded_assignment_isolation_preserves_routing_and_recovers;
          test_case "a fully-dropped lane refuses degraded boot and names the lane" `Quick
            test_fully_dropped_lane_refuses_degraded_boot_and_names_the_lane;
          test_case
            "server degraded init still rejects unavailable lane and media routes"
            `Quick test_server_degraded_init_rejects_uncatalogued_lane_and_media_routes;
          test_case
            "server degraded init disables unreferenced uncatalogued runtimes"
            `Quick test_server_degraded_init_disables_unreferenced_uncatalogued_runtimes;
          test_case "server degraded init preserves lane order"
            `Quick test_server_degraded_init_preserves_lane_order;
          test_case
            "server degraded init rejects uncatalogued default"
            `Quick test_server_degraded_init_rejects_uncatalogued_default;
          test_case "runtime enabled defaults true" `Quick
            test_runtime_toml_enabled_defaults_true;
          test_case "disabled provider excludes all of its bindings" `Quick
            test_runtime_provider_disable_excludes_its_bindings;
          test_case "disabled binding is excluded and rejected when referenced" `Quick
            test_runtime_binding_disable_excludes_only_that_binding;
          test_case "verifier_exact slot must name a configured route" `Quick
            test_verifier_exact_slot_must_name_a_configured_route;
          test_case "exact slot without a body deadline loads degraded" `Quick
            test_exact_slot_without_body_deadline_loads_degraded;
          test_case "exact slot with a body deadline loads" `Quick
            test_exact_slot_with_body_deadline_loads;
          test_case "exact CLI slots carry no body deadline rule" `Quick
            test_exact_cli_slots_carry_no_body_deadline_rule;
          test_case "saving an off lane without a body deadline retains candidates" `Quick
            test_saving_off_lane_without_body_deadline_preserves_candidates;
          test_case "saving an exact slot without a body deadline is refused" `Quick
            test_saving_an_exact_slot_without_body_deadline_is_refused;
          test_case "an existing gap does not block an unrelated save" `Quick
            test_an_existing_gap_does_not_block_an_unrelated_save;
          test_case "a save adding a gap names only the added one" `Quick
            test_a_save_adding_a_gap_names_only_the_added_one;
          test_case "catalog and gap degradation name both reasons" `Quick
            test_catalog_and_gap_degradation_name_both_reasons;
          test_case "unreferenced binding naming an undeclared model fails the load"
            `Quick test_binding_naming_an_undeclared_model_fails_the_load;
          test_case "non-provider top-level namespaces are not bindings" `Quick
            test_non_provider_namespaces_are_not_bindings;
          test_case "deliberate disables stay tolerated drops" `Quick
            test_deliberate_disable_is_still_a_tolerated_drop;
          test_case "of_binding reports an undeclared provider" `Quick
            test_of_binding_reports_an_undeclared_provider;
          test_case "runtime enabled fields require booleans" `Quick
            test_runtime_toml_rejects_non_boolean_enabled;
          test_case "a binding table's enabled requires a boolean" `Quick
            test_a_binding_table_rejects_non_boolean_enabled;
          test_case
            "every routing field names itself in its diagnostic"
            `Quick test_every_routing_field_names_itself_in_its_diagnostic;
          test_case
            "routing reference domains stay distinct"
            `Quick test_routing_reference_domains_stay_distinct;
          test_case
            "strict init rejects assigned runtime absent from AGENT_CORE catalog"
            `Quick test_strict_init_rejects_assigned_runtime_absent_from_agent_core_catalog;
          test_case "atomic runtime getters are consistent after init" `Quick
            test_runtime_atomic_getters_are_consistent_after_init;
          test_case "max-concurrent is optional opt-in" `Quick
            test_runtime_toml_parses_optional_max_concurrent;
          test_case "wizard-default is separate from runtime default marker" `Quick
            test_runtime_toml_separates_wizard_default_from_runtime_default_marker;
          test_case "an unknown binding key is refused" `Quick
            test_runtime_toml_rejects_an_unknown_binding_key;
          test_case "a table inside a binding is refused" `Quick
            test_runtime_toml_rejects_a_table_inside_a_binding;
          test_case "every binding key the parser reads is accepted" `Quick
            test_runtime_toml_accepts_every_binding_key_it_reads;
          test_case "every key of a binding table is accepted" `Quick
            test_a_binding_table_accepts_every_key_it_reads;
          test_case "non-positive max-concurrent is rejected" `Quick
            test_runtime_toml_rejects_non_positive_max_concurrent;
          test_case "max-concurrent flows from binding to provider config" `Quick
            test_runtime_toml_max_concurrent_flows_to_provider_config;
          test_case "effort flows from step to provider config" `Quick
            test_runtime_toml_reasoning_effort_flows_to_provider_config;
          test_case "reasoning-effort flows from model row to provider config" `Quick
            test_a_model_row_effort_flows_to_provider_config;
          test_case "return-progress is optional opt-in" `Quick
            test_runtime_toml_parses_optional_return_progress;
          test_case "repetition samplers are optional opt-in" `Quick
            test_runtime_toml_parses_repetition_samplers;
          test_case "omitted repetition samplers stay None" `Quick
            test_runtime_toml_omitted_repetition_samplers_stay_none;
          test_case "non-positive repeat-penalty is rejected" `Quick
            test_runtime_toml_rejects_non_positive_repeat_penalty;
          test_case "repeat-last-n below -1 is rejected" `Quick
            test_runtime_toml_rejects_repeat_last_n_below_minus_one;
          test_case "HTTP admission-account reaches hosted calls and is cleared for personal keys" `Quick
            test_http_admission_account_parses_and_stays_out_of_person_credentials;
          test_case "the provider priority run limit parses" `Quick
            test_runtime_toml_parses_the_provider_priority_run_limit;
          test_case "a priority run limit below one is rejected" `Quick
            test_runtime_toml_rejects_a_priority_run_limit_below_one;
          test_case "a priority run limit reaches only bindings with max-concurrent" `Quick
            test_a_priority_run_limit_reaches_only_bindings_with_max_concurrent;
          test_case "a priority run limit no binding can use is rejected" `Quick
            test_runtime_toml_rejects_a_priority_run_limit_no_binding_can_use;
          test_case "a priority run limit on an official client is rejected" `Quick
            test_runtime_toml_rejects_a_priority_run_limit_on_an_official_client;
          test_case "repo glm-coding runtimes carry the priority run limit" `Quick
            test_repo_glm_coding_runtimes_carry_the_priority_run_limit;
          test_case "a save changes an admitted allowance live" `Quick
            test_a_save_changes_an_admitted_allowance_live;
          test_case "a resume changes an admitted allowance live" `Quick
            test_a_resume_changes_an_admitted_allowance_live;
          test_case "runtimes on one account that disagree are refused" `Quick
            test_runtimes_on_one_account_that_disagree_are_refused;
          test_case "standalone lanes use standard/background while chat reserves priority" `Quick
            test_standalone_lanes_admission_classes;
          test_case "repetition samplers off the ollama wire are rejected" `Quick
            test_runtime_toml_rejects_repetition_samplers_off_the_ollama_wire;
          test_case "repetition samplers on the ollama wire still parse" `Quick
            test_runtime_toml_keeps_repetition_samplers_on_the_ollama_wire;
          test_case "max-tokens parses and reaches Provider_config" `Quick
            test_runtime_toml_parses_max_tokens;
          test_case "omitted max-tokens stays None" `Quick
            test_runtime_toml_omitted_max_tokens_stays_none;
          test_case "non-positive max-tokens is rejected" `Quick
            test_runtime_toml_rejects_non_positive_max_tokens;
          test_case
            "runtime config admits an official-client runtime"
            `Quick
            test_runtime_config_validation_admits_official_client_runtime;
          test_case
            "unknown capabilities key is rejected at load"
            `Quick test_unknown_capability_key_rejected_at_load;
          test_case
            "model capabilities reject unknown keys and accept declared keys"
            `Quick test_model_capability_keys_checked_at_load;
          test_case
            "max-context: capability-only source uses the catalog cap"
            `Quick test_runtime_max_context_capability_only_uses_catalog_cap;
          test_case
            "max-context: override below the catalog cap wins as override"
            `Quick test_runtime_max_context_override_below_cap_wins_as_override;
          test_case
            "max-context: override above the catalog cap is clamped"
            `Quick test_runtime_max_context_override_above_cap_is_clamped;
          test_case
            "max-context: lane budget is bound by the smallest candidate window"
            `Quick test_lane_budget_is_bound_by_smallest_candidate_window;
          test_case
            "max-context: deferred budget is bound by a later candidate window"
            `Quick test_deferred_budget_is_bound_by_a_later_candidate_window;
          test_case
            "max-context: missing both sources is rejected at load"
            `Quick test_runtime_max_context_missing_both_sources_rejected_at_load;
          test_case
            "max-context: a binding without a window is rejected at load"
            `Quick test_a_binding_without_a_window_is_rejected_at_load;
          test_case
            "assignments: unassigned keeper rides [runtime].default"
            `Quick test_runtime_assignment_default_rider_resolves_to_default_runtime;
          test_case "resolved routing snapshot survives lane reload" `Quick
            test_resolved_routing_snapshot_survives_lane_reload;
          test_case
            "repo runtime.toml declares every mandatory exact-output lane"
            `Quick test_repo_runtime_toml_declares_mandatory_exact_output_lanes;
          test_case
            "repo runtime.toml declares supports-image-input on codex-gpt-5-6 and kimi_acp models"
            `Quick test_repo_runtime_toml_codex_and_kimi_acp_vision_declarations;
          test_case
            "every discovered boot-path fixture declares the mandatory exact-output lanes"
            `Quick test_boot_path_fixtures_declare_mandatory_exact_output_lanes;
          test_case
            "boot reports every unusable mandatory exact-output lane in one error"
            `Quick test_boot_reports_every_unusable_mandatory_exact_output_lane_at_once;
          test_case
            "shipped configs declare a body deadline on every exact HTTP slot"
            `Quick test_shipped_configs_declare_exact_slot_body_deadlines;
          test_case
            "the harness settings ask for what they asked before"
            `Quick test_the_harness_settings_ask_for_what_they_asked_before;
          test_case
            "release-evidence smoke lanes resolve with no environment credential"
            `Quick test_release_evidence_fixture_lanes_resolve_without_environment_credentials
        ; test_case
            "reasoning-effort parses into the typed variant"
            `Quick test_model_reasoning_effort_parses_into_the_typed_variant
        ; test_case
            "reasoning-effort rejects an unknown value at load"
            `Quick test_model_reasoning_effort_rejects_unknown_value_at_load
        ; test_case
            "accepted-reasoning-efforts parse into the typed ladder"
            `Quick test_model_accepted_reasoning_efforts_parse_into_the_typed_list
        ; test_case
            "accepted-reasoning-efforts reject an unknown value at load"
            `Quick
            test_model_accepted_reasoning_efforts_reject_unknown_value_at_load
        ; test_case
            "a model without reasoning-effort leaves it unset"
            `Quick test_model_without_reasoning_effort_leaves_it_unset
        ; test_case
            "a model declaring reasoning-uncontrolled reaches the spec"
            `Quick test_model_reasoning_uncontrolled_parses_into_the_spec
        ; test_case
            "a model without reasoning-uncontrolled is not a declaration"
            `Quick test_model_without_reasoning_uncontrolled_stays_silent
        ; test_case
            "a model declaring both reasoning controls is refused"
            `Quick test_model_declaring_both_reasoning_controls_is_rejected
        ; test_case
            "a model row with turn-timeout-s fails to load"
            `Quick test_model_with_turn_timeout_fails_to_load
        ; test_case
            "load allows a lane that mixes checkpoint owners"
            `Quick test_load_allows_a_lane_that_mixes_checkpoint_owners
        ; test_case
            "edit_config_text edits the file's own text and commits it"
            `Quick test_edit_config_text_reads_the_file_and_commits_the_edit
        ; test_case
            "every wizard choice has a seed exact-output target"
            `Quick test_repo_seed_wizard_choices_have_an_exact_output_target
        ; test_case
            "wizard model rows use provider catalog authority"
            `Quick test_wizard_provider_models_share_catalog_authority
        ; test_case
            "a rowless model is an exact slot only when runtime.toml states every exact read"
            `Quick test_a_rowless_model_is_an_exact_slot_only_when_runtime_toml_states_every_exact_read
        ; test_case
            "a window only a preset answers is not an exact read"
            `Quick test_a_window_only_a_preset_answers_is_not_an_exact_read
        ] )
    ; ( "lsp servers"
      , [ test_case "reads a command per language" `Quick test_lsp_servers_reads_a_command_per_language
        ; test_case "absent is empty" `Quick test_lsp_servers_absent_is_empty
        ; test_case "refuses a language nobody knows" `Quick
            test_lsp_servers_refuses_a_language_nobody_knows
        ; test_case "refuses a value that starts nothing" `Quick
            test_lsp_servers_refuses_a_value_that_starts_nothing
        ; test_case "refuses a stray [lsp] key" `Quick test_lsp_servers_refuses_a_stray_lsp_key
        ; test_case "Runtime.lsp_servers answers the operator, then the table" `Quick
            test_runtime_lsp_servers_answers_the_operator_then_the_table
        ] )
    ; ( "typesafeai"
      , [ test_case "absent is this build's table" `Quick
            test_typesafeai_absent_is_the_shipped_table
        ; test_case "reads a left-out key from this build's table" `Quick
            test_typesafeai_reads_a_left_out_key_from_the_shipped_table
        ; test_case "refuses a key neither file writes" `Quick
            test_typesafeai_refuses_a_key_neither_file_writes
        ; test_case "reads the whole table" `Quick test_typesafeai_reads_the_whole_table
        ; test_case "reads destinations written as table headers" `Quick
            test_typesafeai_reads_destinations_written_as_table_headers
        ; test_case "refuses a stray key" `Quick test_typesafeai_refuses_a_stray_key
        ; test_case "reads integer confidence floor boundaries" `Quick
            test_typesafeai_reads_integer_confidence_floor_boundaries
        ; test_case "refuses a confidence floor outside 0 to 1" `Quick
            test_typesafeai_refuses_a_confidence_floor_outside_0_to_1
        ; test_case "refuses a value that names nothing" `Quick
            test_typesafeai_refuses_a_value_that_names_nothing
        ] )
    ]
