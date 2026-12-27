(* The names the end of a turn is written under: the spelling on the receipt
   row, the class the policies match, and the cause on the decision row. *)

open Test_keeper_terminal_reason_typed_fixture

let test_spelling () =
  List.iter
    (fun (expected, reason) -> Alcotest.(check string) expected expected (Tr.to_wire reason))
    corpus;
  Alcotest.(check string)
    "readers of a stored code compare a connect timeout against this constant"
    Tr.wire_provider_error_connect_failed_timeout
    (Tr.code_of_core_error (failure_of "provider_error_connect_failed:timeout"))
;;

(* The class of a failure, with no wildcard, so a class added later is
   answered here. *)
let class_label = function
  | Tr.Provider_runtime_failure Tr.Transient -> "transient provider failure"
  | Tr.Provider_runtime_failure Tr.Persistent -> "persistent provider failure"
  | Tr.Provider_runtime_failure Tr.Request_rejected -> "rejected provider request"
  | Tr.Runtime_exhausted -> "runtime exhausted"
  | Tr.Config_invalid -> "config invalid"
  | Tr.Authorization_refused -> "authorization refused"
  | Tr.Transcript_corruption -> "transcript corruption"
  | Tr.Official_client_session_refused _ -> "official-client session refused"
  | Tr.Effect_review_required Tr.Provider_attempt_effect_fenced -> "effect fenced"
  | Tr.Effect_review_required Tr.Tool_correction_lost -> "tool correction lost"
  | Tr.Accept_rejected -> "accept rejected"
  | Tr.Effect_review_required Tr.Terminal_effect_failed -> "terminal effect failed"
  | Tr.Internal_error -> "internal error"
  | Tr.No_failure_policy -> "no failure policy"
;;

(* RFC #52028 §2.3: of the connections that did not open, only the [timeout]
   kind is transient, like the network timeouts. *)
let test_failure_class () =
  List.iter
    (fun (wire, expected) ->
       Alcotest.(check string) wire expected (class_label (Tr.failure_class (failure_of wire))))
    [ "config_error", "config invalid"
    ; "provider_error_invalid_config:multimodal_input", "config invalid"
    ; "api_error_auth", "authorization refused"
    ; "api_error_authorization", "authorization refused"
    ; "provider_error_auth", "authorization refused"
    ; "provider_error_authorization", "authorization refused"
    ; "provider_error_timeout:http_operation", "transient provider failure"
    ; "provider_error_connect_failed:timeout", "transient provider failure"
    ; "provider_error_network:timeout", "transient provider failure"
    ; "api_error_timeout", "transient provider failure"
    ; "api_error_network", "transient provider failure"
    ; "api_error_connect_failed", "transient provider failure"
    ; "provider_error_connect_failed:connection_refused", "persistent provider failure"
    ; "provider_error_network:connection_reset:first_token", "persistent provider failure"
    ; "provider_error_parse", "persistent provider failure"
    ; "runtime_connection_closed", "persistent provider failure"
    ; "api_error_invalid_request", "rejected provider request"
    ; "host_stopped_turn", "internal error"
    ; KIE.terminal_effect_failed_kind, "terminal effect failed"
    ; Tr.code_of_core_error terminal_effect_tool_failure, "terminal effect failed"
    ]
;;

(* The cause is chosen from the typed error where the turn ends, and the
   written label reads back only as itself. *)
let test_failure_cause () =
  let cause = Keeper_turn_failure_cause.of_core_error in
  check "a subscription refusal (403) is an authorization refusal"
    (cause
       (Agent_core.Error.Provider
          (Llm_provider.Error.AuthorizationError
             { provider = "claude_code"; detail = "plan has ended" }))
     = Keeper_turn_failure_cause.Authorization_refused);
  check "a credit refusal (400) is an invalid request"
    (cause
       (Agent_core.Error.Api
          (Agent_core.Retry.InvalidRequest
             { message = "credit balance is too low"
             ; reason = Agent_core.Retry.Unknown_invalid_request
             }))
     = Keeper_turn_failure_cause.Invalid_request);
  check "a stream the parser could not read is an unreadable response"
    (cause (Agent_core.Error.Provider (Llm_provider.Error.ParseError { detail = "undeclared_reasoning_member" }))
     = Keeper_turn_failure_cause.Response_unreadable);
  check "a context overflow is its own cause"
    (cause (Agent_core.Error.Api (Agent_core.Retry.ContextOverflow { message = "485k > 400k"; limit = Some 400_000 }))
     = Keeper_turn_failure_cause.Context_overflow);
  check "a plain internal message is an opaque internal cause"
    (cause (Agent_core.Error.Internal "boom") = Keeper_turn_failure_cause.Opaque_internal);
  check "a network error that timed out is a timeout, as the Keeper reads timeouts"
    (cause
       (Agent_core.Error.Provider
          (Llm_provider.Error.NetworkError
             { provider = "p"
             ; kind = Llm_provider.Http_error.Connection_reset
             ; timeout_phase = Some Llm_provider.Http_error.First_token
             ; detail = "first byte"
             }))
     = Keeper_turn_failure_cause.Timed_out);
  check "running out of local sockets is masc's own limit"
    (cause
       (Agent_core.Error.Api
          (Agent_core.Retry.NetworkError
             { message = "EMFILE"; kind = Llm_provider.Http_error.Local_resource_exhaustion }))
     = Keeper_turn_failure_cause.Internal);
  check "a stop reason the agent could not read is an unreadable response"
    (cause (Agent_core.Error.Agent (Agent_core.Error.UnrecognizedStopReason { reason = "pause" }))
     = Keeper_turn_failure_cause.Response_unreadable);
  check "every cause reads back from its own label"
    (List.for_all
       (fun c ->
          Keeper_turn_failure_cause.of_wire (Keeper_turn_failure_cause.to_wire c) = Some c)
       Keeper_turn_failure_cause.all);
  check "every cause has its own label"
    (List.length (List.sort_uniq String.compare (List.map Keeper_turn_failure_cause.to_wire Keeper_turn_failure_cause.all))
     = List.length Keeper_turn_failure_cause.all);
  check "an unknown, padded or empty label is refused"
    (List.for_all
       (fun label -> Keeper_turn_failure_cause.of_wire label = None)
       [ "rate-limited"; " rate_limited"; ""; "Rate_limited" ])
;;

(* #38402: each official-client session refusal is spelled with its own code
   and is still the same refusal in the failure class. *)
let test_session_refusals () =
  List.iter
    (fun refusal ->
       let error = Refusal.core_error refusal in
       Alcotest.(check string)
         "the code the turn ends with"
         (Refusal.code refusal)
         (Tr.code_of_core_error error);
       check
         (Refusal.code refusal ^ " keeps its own refusal")
         (Tr.failure_class error = Tr.Official_client_session_refused refusal))
    Refusal.all;
  Alcotest.(check int)
    "every refusal has its own code"
    (List.length Refusal.all)
    (List.length (List.sort_uniq String.compare (List.map Refusal.code Refusal.all)))
;;

let suites =
  [ ( "how a turn's end is named"
    , [ Alcotest.test_case "the spelling on the receipt row" `Quick test_spelling
      ; Alcotest.test_case "the class of a failure" `Quick test_failure_class
      ; Alcotest.test_case "official-client session refusals" `Quick test_session_refusals
      ; Alcotest.test_case "the cause on the decision row" `Quick test_failure_cause
      ] )
  ]
;;
