open Alcotest
open Masc

(* Canonical-projection consumption drift-guards (agent_core roadmap F4 / F12).
   MASC delegates its zero-usage markers and token arithmetic to AGENT_CORE so the
   api_usage SSOT lives in one place. These trip if a divergent re-spelled
   literal is ever re-introduced on the MASC side. *)

let test_zero_usage_tracks_agent_core_canonical () =
  check bool "Inference_utils.zero_usage = AGENT_CORE zero_api_usage" true
    (Inference_utils.zero_usage = Agent_core.Types.zero_api_usage);
  check bool "Keeper_hooks_agent_core_types.zero_usage = AGENT_CORE zero_api_usage" true
    (Keeper_hooks_agent_core_types.zero_usage = Agent_core.Types.zero_api_usage)

let test_total_tokens_parity_and_excludes_cache () =
  let sample : Agent_core.Types.api_usage =
    {
      Agent_core.Types.input_tokens = 7;
      output_tokens = 5;
      cache_creation_input_tokens = 3;
      cache_read_input_tokens = 2;
      cost_usd = Some 0.01;
    }
  in
  (* input + output only — cache tokens are excluded by the projection. *)
  check int "total_tokens excludes cache tokens" 12
    (Inference_utils.total_tokens sample);
  check int "total_tokens parity with AGENT_CORE projection"
    (Agent_core.Types.total_tokens sample)
    (Inference_utils.total_tokens sample)

let test_utf8_sanitization_preserves_tool_failure_provenance () =
  let open Agent_core.Types in
  let message : message =
    { origin = Llm_provider.Types.Conversation;
      role = Tool;
      content =
        [
          ToolResult
            {
              tool_use_id = "tool-\255";
              content = "failure-\255";
              outcome =
                Tool_failed
                  {
                    failure_kind = Validation_error;
                    error_class = Some Deterministic;
                  };
              json = None;
              content_blocks = None;
            };
        ];
      name = None;
      tool_call_id = None;
      metadata = [];
    }
  in
  match (Inference_utils.sanitize_message_utf8 message).content with
  | [ ToolResult { outcome; _ } ] ->
      check bool "failure provenance preserved" true
        (outcome
         = Tool_failed
             {
               failure_kind = Validation_error;
               error_class = Some Deterministic;
             })
  | _ -> fail "expected one ToolResult"

let () =
  Alcotest.run "Inference_utils"
    [
      ( "canonical projection consumption",
        [
          test_case "zero_usage markers track AGENT_CORE canonical" `Quick
            test_zero_usage_tracks_agent_core_canonical;
          test_case "total_tokens parity, excludes cache tokens" `Quick
            test_total_tokens_parity_and_excludes_cache;
        ] );
      ( "tool result sanitation",
        [
          test_case "typed failure provenance survives UTF-8 sanitation" `Quick
            test_utf8_sanitization_preserves_tool_failure_provenance;
        ] );
    ]
