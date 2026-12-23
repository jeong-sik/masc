(** agent-core boundary end-to-end regression: an empty completion whose OpenAI/GLM wire
    [finish_reason] is the overflow token must classify as
    [Retry.ContextOverflow], not provider-unavailability.

    The pre-existing attribution suite injected a PRE-TYPED
    [Types.ContextWindowExceeded] straight into [empty_completion_error], so it
    never exercised the wire decoder ([Stop_reason_wire]) or the OpenAI/GLM
    parsers that actually produce that stop_reason from a raw provider response.
    That left the wire root untested: [wire_finish_of_string] mapped the
    overflow token to [Other _ -> Types.Unknown], and GLM dropped the
    stop_reason entirely, so the #2659/#2696 [verdict_of_empty_completion]
    classifier was unreachable on the real path while the suite stayed green.

    This suite drives the raw wire [finish_reason] string through the real
    parse paths (both OpenAI-compatible and GLM) and asserts the resulting
    typed [stop_reason] reaches the classifier as [ContextOverflow]. *)

open Agent_core
module Http_error = Llm_provider.Http_error
module Types = Llm_provider.Types
module Wire = Llm_provider.Stop_reason_wire
module Parse = Llm_provider.Backend_openai_parse
module Glm = Llm_provider.Backend_glm
module Retry = Llm_provider.Retry
module Attribution = Provider_failure_attribution

(* Canonical overflow wire token — the same string [Types.stop_reason_of_string]
   already decodes; the OpenAI/GLM finish-reason decoder must now agree. *)
let overflow_token = "model_context_window_exceeded"

(* Minimal OpenAI/GLM chat-completion 200 body: an all-empty assistant message
   carrying the given wire finish_reason. This is the empty-turn shape the
   parsers fail closed on ([content = []]). *)
let empty_completion_body ~finish_reason =
  Printf.sprintf
    {|{"id":"resp-1","model":"glm-4","choices":[{"index":0,"finish_reason":%S,"message":{"role":"assistant","content":""}}]}|}
    finish_reason
;;

let stop_reason_testable =
  Alcotest.testable
    (fun fmt r -> Format.pp_print_string fmt (Types.show_stop_reason r))
    ( = )
;;

(* Extract the typed stop_reason from a parser result, failing the test with a
   descriptive message on any non-empty-completion outcome. *)
let empty_completion_stop_reason label = function
  | Error (Parse.Empty_completion e) -> e.Parse.stop_reason
  | Error (Parse.Provider_error { message; _ }) ->
    Alcotest.failf "%s: expected Empty_completion, got Provider_error %s" label message
  | Error (Parse.Unreadable_response message) ->
    Alcotest.failf "%s: expected Empty_completion, got Unreadable_response %s" label message
  | Ok _ -> Alcotest.failf "%s: expected Empty_completion, got Ok (non-empty turn)" label
;;

(* --- Wire decoder: parse-time and streaming paths both decode the token --- *)
let test_wire_decodes_overflow () =
  Alcotest.check
    stop_reason_testable
    "provisional_of_string (streaming) decodes overflow token"
    Types.ContextWindowExceeded
    (Wire.provisional_of_string overflow_token);
  Alcotest.check
    stop_reason_testable
    "of_finish (parse-time) decodes overflow token"
    Types.ContextWindowExceeded
    (Wire.of_finish (Wire.wire_finish_of_string overflow_token) ~has_tool_blocks:false)
;;

(* --- OpenAI-compatible parser: empty overflow completion carries the token --- *)
let test_openai_parse_overflow () =
  let body = empty_completion_body ~finish_reason:overflow_token in
  Alcotest.check
    stop_reason_testable
    "OpenAI parse of overflow empty completion"
    Types.ContextWindowExceeded
    (empty_completion_stop_reason "openai" (Parse.parse_openai_response_result body))
;;

(* --- GLM parser: same, via the P1#2-fixed [parse_response_result] seam --- *)
let test_glm_parse_overflow () =
  let body = empty_completion_body ~finish_reason:overflow_token in
  Alcotest.check
    stop_reason_testable
    "GLM parse of overflow empty completion"
    Types.ContextWindowExceeded
    (empty_completion_stop_reason "glm" (Glm.parse_response_result body))
;;

(* --- Classifier reachability driven from the WIRE-decoded stop_reason --- *)
let test_classifier_reachable_from_wire () =
  let body = empty_completion_body ~finish_reason:overflow_token in
  let stop_reason = empty_completion_stop_reason "glm" (Glm.parse_response_result body) in
  match Retry.verdict_of_empty_completion ~stop_reason ~message:"e2e" with
  | Retry.Empty_overflow (Retry.ContextOverflow { limit = None; _ }) -> ()
  | Retry.Empty_overflow other ->
    Alcotest.failf "expected ContextOverflow, got %s" (Retry.error_message other)
  | Retry.Empty_attributed | Retry.Empty_unattributed _ ->
    Alcotest.fail "verdict_of_empty_completion did not read the wire-decoded overflow"
;;

(* --- Full boundary: empty_completion_error -> Api ContextOverflow. Mirrors the
       existing attribution test but sources the stop_reason from the GLM parse
       of a raw wire body instead of a literal [Types.ContextWindowExceeded]. --- *)
let test_attribution_end_to_end () =
  let body = empty_completion_body ~finish_reason:overflow_token in
  let stop_reason = empty_completion_stop_reason "glm" (Glm.parse_response_result body) in
  match
    Attribution.core_error_of_http_error (Http_error.empty_completion_error ~stop_reason)
  with
  | Error.Api (Retry.ContextOverflow { limit = None; _ }) -> ()
  | other -> Alcotest.failf "expected Api ContextOverflow, got %s" (Error.to_string other)
;;

(* --- Negative control: a non-overflow finish_reason on an empty turn must not
       reach the overflow arm. It lands in EmptyCompletion, which #32497 split
       out of ProviderUnavailable on 2026-09-02; what this guards is that the
       overflow routing does not swallow it, not which of the two it is. --- *)
let test_non_overflow_control () =
  let body = empty_completion_body ~finish_reason:"stop" in
  let stop_reason = empty_completion_stop_reason "glm" (Glm.parse_response_result body) in
  Alcotest.check
    stop_reason_testable
    "non-overflow finish_reason parses as EndTurn"
    Types.EndTurn
    stop_reason;
  match
    Attribution.core_error_of_http_error (Http_error.empty_completion_error ~stop_reason)
  with
  | Error.Provider (Llm_provider.Error.EmptyCompletion _) -> ()
  | other ->
    Alcotest.failf
      "expected EmptyCompletion for non-overflow empty turn, got %s"
      (Error.to_string other)
;;

let () =
  Alcotest.run
    "overflow wire e2e"
    [ ( "wire decoder"
      , [ Alcotest.test_case "decodes overflow token" `Quick test_wire_decodes_overflow ]
      )
    ; ( "parse paths"
      , [ Alcotest.test_case "openai empty overflow" `Quick test_openai_parse_overflow
        ; Alcotest.test_case "glm empty overflow" `Quick test_glm_parse_overflow
        ] )
    ; ( "classifier reachability"
      , [ Alcotest.test_case
            "classifier fires from wire-decoded stop_reason"
            `Quick
            test_classifier_reachable_from_wire
        ; Alcotest.test_case "attribution end to end" `Quick test_attribution_end_to_end
        ; Alcotest.test_case "non-overflow control" `Quick test_non_overflow_control
        ] )
    ]
;;
