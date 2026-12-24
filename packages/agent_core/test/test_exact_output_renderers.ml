(* Leaf renderers of the exact-output error family (#27861). The one case
   here checks that provider strings never reach a rendered line. The wording
   of the other renderers is not pinned: callers log it or put it in a detail
   field and decide on the typed value. The flow-level renderer is checked
   against real terminal flows in test_exact_output_flow. *)

open Alcotest
module EO = Agent_core.Exact_output
module Http_error = Llm_provider.Http_error

let test_execution_error_does_not_render_provider_strings () =
  let private_value = "private payload\nforged line" in
  let failure kind = Http_error.ProviderFailure { kind; message = private_value } in
  let cases : (Http_error.http_error * string) list =
    [ ( failure
          (Http_error.Capacity_exhausted
             { scope = Http_error.Failure_scope_model; retry_after = None; model = Some private_value })
      , "capacity_exhausted:model" )
    ; failure (Http_error.Hard_quota { retry_after = None }), "hard_quota"
    ; failure (Http_error.Capability_mismatch { capability = Some private_value }), "capability_mismatch"
    ; ( failure (Http_error.Cli_policy_invalid { tool_name = Some private_value; rule = Some 7 })
      , "cli_policy_invalid:rule_7" )
    ; ( failure (Http_error.Cli_policy_invalid { tool_name = Some private_value; rule = None })
      , "cli_policy_invalid" )
    ; ( failure (Http_error.Cli_startup_failed { reason = Http_error.Executable_unavailable })
      , "cli_startup_failed:executable_unavailable" )
    ; failure (Http_error.Provider_parse_error { parser = Some private_value }), "provider_parse_error"
    ; ( failure (Http_error.Provider_wire_error { format = Http_error.Sse; kind = Http_error.Malformed_payload })
      , "provider_wire_error:sse:malformed_payload" )
    ; ( failure (Http_error.Provider_reported_error { error_type = Some private_value })
      , "provider_reported_error" )
    ; failure Http_error.Provider_interrupted, "provider_interrupted"
    ; failure (Http_error.Response_body_too_large { limit_bytes = 1024 }), "response_body_too_large:1024"
    ; ( failure (Http_error.Empty_completion { stop_reason = Llm_provider.Types.Unknown private_value })
      , "empty_completion:unknown" )
    ; ( failure (Http_error.Empty_completion { stop_reason = Llm_provider.Types.EndTurn })
      , "empty_completion:end_turn" )
    ; failure (Http_error.Context_overflow { limit = Some 4096 }), "context_overflow:limit_4096"
    ; ( failure (Http_error.Unknown_provider_failure { reason = Some private_value })
      , "unknown_provider_failure" )
    ; ( Http_error.ProviderTerminal { kind = Http_error.Other private_value; message = private_value }
      , "provider_terminal:other" )
    ]
  in
  List.iter
    (fun (error, kind) ->
       check
         string
         kind
         (Printf.sprintf "completion failed (%s, sent)" kind)
         (EO.execution_error_cause_to_string
            (EO.Completion_failed { error; dispatch = EO.Generation_dispatch_started })))
    cases
;;

let () =
  run
    "exact_output_renderers"
    [ ( "renderers"
      , [ test_case
            "execution errors omit provider strings"
            `Quick
            test_execution_error_does_not_render_provider_strings
        ] )
    ]
;;
