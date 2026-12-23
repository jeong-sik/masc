(* The keys a [capabilities] block may declare for a model the catalog knows
   that the adapter drops on the floor for it (#37435). The diagnostic says
   to delete them from runtime.toml. *)

open Alcotest

let caps_with ~supports_tool_choice ~supports_response_format_json ~supports_structured_output
    ~supports_top_k ~supports_min_p
  =
  { Runtime_schema.model_capabilities_default with
    supports_tool_choice
  ; supports_response_format_json
  ; supports_structured_output
  ; supports_top_k
  ; supports_min_p
  }
;;

let test_declared_dropped_keys_are_named () =
  check (list string) "no declaration, no names"
    []
    (Runtime_adapter.dropped_capability_key_names
       (caps_with ~supports_tool_choice:None ~supports_response_format_json:None
          ~supports_structured_output:None ~supports_top_k:None ~supports_min_p:None));
  check (list string) "only the declared dropped keys are named"
    [ "supports-tool-choice"; "supports-structured-output" ]
    (Runtime_adapter.dropped_capability_key_names
       (caps_with ~supports_tool_choice:(Some false)
          ~supports_response_format_json:None ~supports_structured_output:(Some false)
          ~supports_top_k:None ~supports_min_p:None));
  check (list string) "both exercise both ways"
    [ "supports-tool-choice"; "supports-response-format-json" ]
    (Runtime_adapter.dropped_capability_key_names
       (caps_with ~supports_tool_choice:(Some true)
          ~supports_response_format_json:(Some true) ~supports_structured_output:None
          ~supports_top_k:None ~supports_min_p:None))
;;

(* The TOML loader requires these lines when [top-k] / [min-p] is set, so the
   warning must leave them alone even when the model is catalogued. *)
let test_sampling_allowances_are_not_called_dropped () =
  check (list string) "top-k and min-p lines are not named"
    []
    (Runtime_adapter.dropped_capability_key_names
       (caps_with ~supports_tool_choice:None ~supports_response_format_json:None
          ~supports_structured_output:None ~supports_top_k:(Some true) ~supports_min_p:(Some true)))
;;

let test_a_base_ending_in_slashes_keeps_one_version_prefix () =
  List.iter
    (fun base_url ->
       check string base_url "/chat/completions"
         (Runtime_adapter.normalize_http_request_path
            ~kind:Llm_provider.Provider_config.OpenAI_compat
            ~base_url
            ~request_path:"/v1/chat/completions"))
    [ "https://h.example/v1"; "https://h.example/v1/"; "https://h.example/v1//" ]
;;

let () =
  run "dropped model capabilities"
    [ ( "naming"
      , [ test_case "only declared dropped keys are named" `Quick
            test_declared_dropped_keys_are_named
        ; test_case "top-k and min-p allowances are not named" `Quick
            test_sampling_allowances_are_not_called_dropped
        ] )
    ; ( "request path"
      , [ test_case "a base ending in slashes keeps one version prefix" `Quick
            test_a_base_ending_in_slashes_keeps_one_version_prefix
        ] )
    ]
