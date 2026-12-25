open Agent_core_test_deps
open Llm_provider
open Input_budget

let rules =
  [ holds "of_provider_config derives Anthropic budget from catalog ceiling" (fun () ->
      let caps =
        { Capabilities.anthropic_capabilities with
          max_context_tokens = Some 200_000
        ; max_output_tokens = Some 8_192
        }
      in
      let config =
        Provider_config.make
          ~kind:Provider_config.Anthropic
          ~model_id:"claude-sonnet"
          ~base_url:"https://api.anthropic.com"
          ~model_capabilities_override:caps
          ()
      in
      match resolve config, of_provider_config config with
      | Ok budget, Ok limit ->
        budget.max_context_tokens = 200_000
        && budget.reserved_output_tokens = 8_192
        && to_int limit = 191_808
        && (limit :> int) = 191_808
        && admits limit ~input_tokens:191_808
        && not (admits limit ~input_tokens:191_809)
      | (Ok _ | Error _), (Ok _ | Error _) -> false)
  ; holds "of_provider_config reserves 0 when optional envelope omits max_tokens" (fun () ->
      let caps =
        { Capabilities.openai_compat_chat_capabilities with
          max_context_tokens = Some 400_000
        ; max_output_tokens = Some 128_000
        }
      in
      let config =
        Provider_config.make
          ~kind:Provider_config.OpenAI_compat
          ~model_id:"gpt-5.4"
          ~base_url:"https://api.example.test"
          ~model_capabilities_override:caps
          ()
      in
      match resolve config with
      | Ok budget ->
        budget.max_context_tokens = 400_000
        && budget.reserved_output_tokens = 0
        && to_int budget.max_input_tokens = 400_000
      | Error _ -> false)
  ; holds "of_provider_config clamps OpenAI explicit max_tokens and tracks #53504 arithmetic" (fun () ->
      let caps =
        { Capabilities.openai_compat_chat_capabilities with
          max_context_tokens = Some 400_000
        ; max_output_tokens = Some 128_000
        }
      in
      let config =
        Provider_config.make
          ~kind:Provider_config.OpenAI_compat
          ~model_id:"gpt-5.4"
          ~base_url:"https://api.example.test"
          ~max_tokens:128_000
          ~model_capabilities_override:caps
          ()
      in
      match of_provider_config config with
      | Ok limit -> (limit :> int) = 272_000
      | Error _ -> false)
  ; holds "of_provider_config rejects reserved >= window and invalid windows" (fun () ->
      let eq_window_caps =
        { Capabilities.openai_compat_chat_capabilities with
          max_context_tokens = Some 1_000
        ; max_output_tokens = Some 2_000
        }
      in
      let eq_cfg =
        Provider_config.make
          ~kind:Provider_config.OpenAI_compat
          ~model_id:"eq-win"
          ~base_url:"https://api.example.test"
          ~max_tokens:1_000
          ~model_capabilities_override:eq_window_caps
          ()
      in
      let no_ctx =
        Provider_config.make
          ~kind:Provider_config.Anthropic
          ~model_id:"unknown-ctx"
          ~base_url:"https://api.anthropic.com"
          ~max_tokens:1024
          ()
      in
      let zero_ctx =
        Provider_config.make
          ~kind:Provider_config.Anthropic
          ~model_id:"zero-ctx"
          ~base_url:"https://api.anthropic.com"
          ~max_context:0
          ~max_tokens:1024
          ()
      in
      let same = Result.equal ~ok:equal ~error:equal_error in
      same
        (of_provider_config eq_cfg)
        (Error
           (Output_reservation_exceeds_window
              { model_id = "eq-win"
              ; max_context_tokens = 1_000
              ; reserved_output_tokens = 1_000
              }))
      && same
           (of_provider_config no_ctx)
           (Error (Missing_context_window { model_id = "unknown-ctx" }))
      && same
           (of_provider_config zero_ctx)
           (Error
              (Non_positive_context_window { model_id = "zero-ctx"; max_context_tokens = 0 })))
  ]
;;

let suites = [ "input_budget", rules ]
