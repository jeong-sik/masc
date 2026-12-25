open Alcotest
open Masc
open Test_runtime_config_validity_fixture

module Exact_output = Agent_core.Exact_output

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
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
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
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg ->
           failf
             "provider-qualified catalog row should satisfy strict runtime \
              capability gate: %s"
             msg
       | Ok () ->
         check (option bool) "provider-qualified preserve policy" None
           (Runtime_inference.for_runtime ~name:(Runtime.get_default_runtime_id ()))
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

let suites =
  [ ( "materialized catalog selection"
    , [ test_case "selected context survives catalog replacement" `Quick
            (test_runtime_selection_owns_catalog ~initially_known:true ~fact:Context_window)
      ; test_case "selected context absence survives catalog replacement" `Quick
            (test_runtime_selection_owns_catalog ~initially_known:false ~fact:Context_window)
      ; test_case "selected price survives catalog replacement" `Quick
            (test_runtime_selection_owns_catalog ~initially_known:true ~fact:Price_row)
      ; test_case "selected price absence survives catalog replacement" `Quick
            (test_runtime_selection_owns_catalog ~initially_known:false ~fact:Price_row)
      ] )
  ; ( "catalog"
    , [ test_case "deployment AGENT_CORE catalog covers live RunPod MTP runtime" `Quick
            test_deployment_agent_core_model_catalog_covers_live_runpod_mtp
      ; test_case
            "deployment AGENT_CORE catalog covers GLM typed streaming reasoning"
            `Quick
            test_deployment_agent_core_model_catalog_covers_glm_streaming_reasoning
      ; test_case
            "deployment AGENT_CORE catalog covers live RunPod RTX A6000 Gemma runtime"
            `Quick test_deployment_agent_core_model_catalog_covers_live_runpod_rtxa6000_gemma
      ; test_case
            "deployment AGENT_CORE catalog covers local Gemma4 E2B QAT runtime"
            `Quick test_deployment_agent_core_model_catalog_covers_local_gemma4_e2b_qat
      ; test_case
            "deployment AGENT_CORE catalog preserves typed thinking/replay axes"
            `Quick test_deployment_agent_core_model_catalog_preserve_axes_resolve
      ; test_case
            "deployment AGENT_CORE catalog modality priority strings resolve"
            `Quick test_deployment_agent_core_model_catalog_modality_priorities_resolve
      ; test_case
            "runtime capability gate uses provider-qualified AGENT_CORE catalog rows"
            `Quick test_runtime_capability_gate_uses_provider_qualified_catalog
      ; test_case
            "gemini provider resolves capabilities under its own label"
            `Quick test_gemini_provider_resolves_capabilities_under_its_own_label
      ; test_case "runtime locality uses provider schema" `Quick
            test_runtime_locality_uses_provider_schema
      ; test_case
            "model capabilities reject unknown keys and accept declared keys"
            `Quick test_model_capability_keys_checked_at_load
      ; test_case
            "a rowless model is an exact slot only when runtime.toml states every exact read"
            `Quick test_a_rowless_model_is_an_exact_slot_only_when_runtime_toml_states_every_exact_read
      ] )
  ]
