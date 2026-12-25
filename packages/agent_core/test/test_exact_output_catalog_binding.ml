open Agent_core_test_deps
open Llm_provider
open Exact_output_catalog_binding
module Caps = Capabilities

let rules =
  [ holds "exact catalog binding preserves reasoning efforts and thinking control" (fun () ->
      let toml =
        "[[providers]]\n\
     id = \"openrouter\"\n\
     kind = \"openai_compat\"\n\
     base_url = \"https://openrouter.ai/api/v1\"\n\
     request_path = \"/chat/completions\"\n\
     auth = \"none\"\n\
     capabilities_base = \"openai_chat_extended\"\n\
     [[models]]\n\
     model_id = \"deepseek/deepseek-v4-flash\"\n\
     provider_name = \"openrouter\"\n\
     accepted_reasoning_efforts = [\"none\", \"low\", \"high\"]\n\
     thinking_control_format = \"reasoning_effort\"\n\
     supports_reasoning = true\n"
      in
      match Model_catalog.of_toml_string ~source:"reasoning test" toml with
      | Ok catalog ->
        (match Model_catalog.provider_entries catalog, Model_catalog.model_entries catalog with
         | [ provider ], [ model ] ->
           let caps = capabilities_of_catalog_binding
               ~wire:provider.kind ~request_path:provider.request_path provider model
           in
           caps.supports_reasoning = true
           && caps.thinking_control_format = Caps.Reasoning_effort
           && caps.accepted_reasoning_efforts
              = Some [ Reasoning_effort.None_; Reasoning_effort.Low; Reasoning_effort.High ]
         | _ -> false)
      | Error _ -> false)
  ; holds "exact catalog binding clears reasoning efforts when reasoning is unsupported" (fun () ->
      let toml =
        "[[providers]]\n\
     id = \"openrouter\"\n\
     kind = \"openai_compat\"\n\
     base_url = \"https://openrouter.ai/api/v1\"\n\
     request_path = \"/chat/completions\"\n\
     auth = \"none\"\n\
     capabilities_base = \"openai_chat_extended\"\n\
     [[models]]\n\
     model_id = \"non-reasoning-model\"\n\
     provider_name = \"openrouter\"\n\
     accepted_reasoning_efforts = [\"low\", \"high\"]\n\
     supports_reasoning = false\n"
      in
      match Model_catalog.of_toml_string ~source:"non-reasoning test" toml with
      | Ok catalog ->
        (match Model_catalog.provider_entries catalog, Model_catalog.model_entries catalog with
         | [ provider ], [ model ] ->
           let caps = capabilities_of_catalog_binding
               ~wire:provider.kind ~request_path:provider.request_path provider model
           in
           caps.supports_reasoning = false
           && caps.accepted_reasoning_efforts = None
         | _ -> false)
      | Error _ -> false)
  ; holds "exact catalog binding gates forced tool choice on supports_tool_choice" (fun () ->
      let toml =
        "[[providers]]\n\
     id = \"ollama\"\n\
     kind = \"openai_compat\"\n\
     base_url = \"http://127.0.0.1:11434\"\n\
     request_path = \"/v1/chat/completions\"\n\
     auth = \"none\"\n\
     capabilities_base = \"openai_chat\"\n\
     [[models]]\n\
     model_id = \"no-tools-model\"\n\
     provider_name = \"ollama\"\n\
     supports_tool_choice = false\n\
     supports_required_tool_choice = true\n\
     supports_named_tool_choice = true\n"
      in
      match Model_catalog.of_toml_string ~source:"tool choice gating test" toml with
      | Ok catalog ->
        (match Model_catalog.provider_entries catalog, Model_catalog.model_entries catalog with
         | [ provider ], [ model ] ->
           let caps = capabilities_of_catalog_binding
               ~wire:provider.kind ~request_path:provider.request_path provider model
           in
           caps.supports_tool_choice = false
           && caps.supports_required_tool_choice = false
           && caps.supports_named_tool_choice = false
         | _ -> false)
      | Error _ -> false)
  ; holds "exact functional capability projection has a stable golden" (fun () ->
      let fixture =
        { Caps.default_capabilities with
          max_context_tokens = Some 8
        ; max_output_tokens = Some 3
        ; supports_response_format_json = true
        ; supports_structured_output = false
        ; supports_multimodal_inputs = true
        ; supports_image_input = true
        ; supports_audio_input = false
        ; supports_video_input = false
        ; supports_document_input = true
        ; modality_priority = Modality.Visual_first
        ; supports_system_prompt = true
        ; task = None
        ; supported_models = Some [ "model-b"; "model-a" ]
        }
      in
      functional_capability_projection
        fixture
        ~anthropic_thinking_control:(Some Caps.Anthropic_adaptive_default)
      = [ "agent_core-exact-output-functional-capabilities-v2"
        ; "max_context=some:8"
        ; "serving_constraint=none"
        ; "max_output=some:3"
        ; "json_mode=1"
        ; "json_schema_dialect=openai_json_schema"
        ; "native_schema=0"
        ; "multimodal=1"
        ; "image=1"
        ; "audio=0"
        ; "video=0"
        ; "document=1"
        ; "function_response_parts=0"
        ; "modality_priority=visual_first"
        ; "system_prompt=1"
        ; "assistant_prefill=1"
        ; "task=none"
        ; "supported_models=some:model-a,model-b"
        ; "anthropic_thinking=adaptive_default"
        ])
  ; holds "exact functional capability projection is field-sensitive" (fun () ->
      let base = Caps.default_capabilities in
      let baseline = functional_capability_projection base ~anthropic_thinking_control:None in
      List.for_all
        (fun changed ->
           functional_capability_projection changed ~anthropic_thinking_control:None
           <> baseline)
        [ { base with max_context_tokens = Some 1 }
        ; { base with max_output_tokens = Some 1 }
        ; { base with supports_response_format_json = true }
        ; { base with supports_structured_output = true }
        ; { base with supports_multimodal_inputs = true }
        ; { base with supports_image_input = true }
        ; { base with supports_audio_input = true }
        ; { base with supports_video_input = true }
        ; { base with supports_document_input = true }
        ; { base with modality_priority = Modality.Visual_first }
        ; { base with supports_system_prompt = not base.supports_system_prompt }
        ; { base with supports_assistant_prefill = not base.supports_assistant_prefill }
        ; { base with task = Some Caps.Transcription }
        ; { base with supported_models = Some [ "one" ] }
        ]
      && functional_capability_projection
           base
           ~anthropic_thinking_control:(Some Caps.Anthropic_always_adaptive)
         <> baseline)
  ]
;;

let suites = [ "exact_output_catalog_binding", rules ]
