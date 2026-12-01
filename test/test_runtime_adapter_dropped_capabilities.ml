(* The keys a [capabilities] block may declare for a model the catalog knows
   that the adapter drops on the floor for it (#37435). The diagnostic points
   at the only fix: replace the catalog with AGENT_CORE_MODEL_CATALOG. *)

open Alcotest

let caps_with ~supports_tool_choice ~supports_response_format_json ~supports_structured_output
  =
  { Runtime_schema.model_capabilities_default with
    supports_tool_choice
  ; supports_response_format_json
  ; supports_structured_output
  }
;;

let test_declared_dropped_keys_are_named () =
  check (list string) "no declaration, no names"
    []
    (Runtime_adapter.dropped_capability_key_names
       (caps_with ~supports_tool_choice:None ~supports_response_format_json:None
          ~supports_structured_output:None));
  check (list string) "only the declared dropped keys are named"
    [ "supports-tool-choice"; "supports-structured-output" ]
    (Runtime_adapter.dropped_capability_key_names
       (caps_with ~supports_tool_choice:(Some false)
          ~supports_response_format_json:None ~supports_structured_output:(Some false)));
  check (list string) "both exercise both ways"
    [ "supports-tool-choice"; "supports-response-format-json" ]
    (Runtime_adapter.dropped_capability_key_names
       (caps_with ~supports_tool_choice:(Some true)
          ~supports_response_format_json:(Some true) ~supports_structured_output:None))
;;

let () =
  run "dropped model capabilities"
    [ ( "naming"
      , [ test_case "only declared dropped keys are named" `Quick
            test_declared_dropped_keys_are_named
        ] )
    ]
