module D = Masc.Keeper_turn_disposition
module Code = Masc.Keeper_turn_terminal_code
module Legacy = Masc.Keeper_turn_terminal
module Registry = Masc.Keeper_registry
module Unified_types = Masc.Keeper_unified_turn_types
module Status_blocker = Masc.Keeper_status_bridge_blocker

(* ===== Round-trip ============================================== *)

(* Round-trip is asymmetric:
   - [to_wire] is total (every disposition produces a string).
   - [of_wire] is best-effort. Recognised app strings round-trip.
     Recognised runtime wires round-trip via projection.
     Parametrised runtime payloads (Provider_runtime_error of string,
     Agent_core_error of { wire; timeout }) and
     unrecognised legacy wires deserialise to [Unknown { raw_error }];
     no round-trip is possible because the wire is flat: no prefix
     names the constructor a payload came from. *)
let round_trippable : (string * D.t) list =
  [ "Success", D.Success
  ; "Checkpoint", D.Checkpoint
  ; "Input_required", D.Input_required
  ; "External_cancel", D.External_cancel
  ; "Unknown empty", D.Unknown { raw_error = "" }
  ; "Unknown raw", D.Unknown { raw_error = "fresh_unmapped_label" }
  ; (* Runtime wires that Code.of_wire_exact recognises losslessly (no payload
     or payload-loss is acceptable). *)
    "Provider_error/Fiber", D.Provider_error Code.Fiber_unresolved
  ]
;;

let test_round_trip_recognised () =
  List.iter
    (fun (label, t) ->
       let wire = D.to_wire t in
       let parsed = D.of_wire wire in
       Alcotest.(check bool)
         (label ^ " round-trip via to_wire/of_wire")
         true
         (D.equal t parsed))
    round_trippable
;;

(* Documented asymmetric cases: parametrised payloads survive serialisation
   but deserialise to [Unknown { raw_error = wire }] because the wire
   loses the constructor identity. *)
let test_round_trip_lossy_payloads () =
  let cases =
    [ ( "Provider_error/Provider_runtime payload"
      , D.Provider_error (Code.Provider_runtime_error "p_500")
      , "p_500" )
    ; ( "Provider_error/Sdk payload"
      , D.Provider_error
          (Code.of_core_error ~wire:"api_error_overloaded" ~timeout:None)
      , "api_error_overloaded" )
    ]
  in
  List.iter
    (fun (label, t, expected_raw) ->
       let wire = D.to_wire t in
       Alcotest.(check string) (label ^ " to_wire") expected_raw wire;
       match D.of_wire wire with
       | D.Unknown { raw_error } ->
         Alcotest.(check string)
           (label ^ " of_wire → Unknown raw_error")
           expected_raw
           raw_error
       | other -> Alcotest.failf "%s expected Unknown, got %s" label (D.to_wire other))
    cases
;;

(* ===== Projection (of_termination_code) ======================= *)

let runtime_codes_to_projection : (string * Code.t * D.t) list =
  [ "Healthy", Code.Healthy, D.Success

  ; ( "Provider_runtime"
    , Code.Provider_runtime_error "p"
    , D.Provider_error (Code.Provider_runtime_error "p") )
  ; "Fiber", Code.Fiber_unresolved, D.Provider_error Code.Fiber_unresolved
  ; ( "Sdk"
    , Code.of_core_error ~wire:"api_error_server:502" ~timeout:None
    , D.Provider_error
        (Code.of_core_error ~wire:"api_error_server:502" ~timeout:None) )
  ]
;;

let test_projection () =
  List.iter
    (fun (label, code, expected) ->
       let actual = D.of_termination_code code in
       Alcotest.(check bool) (label ^ " projection") true (D.equal expected actual))
    runtime_codes_to_projection
;;

let test_lossy_terminal_wire_never_manufactures_typed_cause () =
  [ "turn_wall_clock_timeout"; "stale_turn_timeout"; "exception" ]
  |> List.iter (fun wire ->
    match Code.of_wire_exact wire with
    | Some _ -> Alcotest.failf "%s unexpectedly decoded as a typed cause" wire
    | None ->
      Alcotest.(check bool)
        (wire ^ " remains generic unknown")
        true
        (D.equal
           (D.Unknown { raw_error = wire })
           (D.of_wire wire)))
;;

let test_native_isolation_diagnosis () =
  let module Refusal = Keeper_account_refusal in
  let raw_error = "opaque-config-value" in
  let diagnose refusal =
    let core_error = Refusal.core_error refusal in
    let terminal = Legacy.of_failure ~raw_error core_error in
    let expected = Refusal.to_string refusal in
    Alcotest.(check string) "turn uses the safe reason" expected terminal.summary;
    let reason =
      Unified_types.registry_failure_reason_of_terminal_reason
        ~core_error terminal ~raw_error
        ~terminal_error_origin:(Unified_types.Terminal_error_from
          { runtime_id = "original.client"; attempt = 3 })
      |> Option.get
    in
    let surface =
      Status_blocker.runtime_blocker_surface_of_failure_reason
        ~latest_receipt:(fun () -> Masc.Keeper_execution_receipt.No_receipt)
        reason
      |> Option.get
    in
    Alcotest.(check bool) "blocker carries the diagnosis" true
      (String_util.contains_substring (Lazy.force surface.summary) expected);
    Alcotest.(check bool) "no untrusted text in the blocker" false
      (String_util.contains_substring (Lazy.force surface.summary) raw_error);
    reason, terminal.next_action, surface.blocker_class
  in
  (match diagnose Refusal.Client_needs_native_tools with
   | Registry.Provider_runtime_error { runtime_id = Some "original.client"; _ },
     Some "inspect_runtime_attempts", Status_blocker.Blocked_by_provider_runtime_error -> ()
   | _ -> Alcotest.fail "one client's limitation was attributed to the entire configuration");
  match diagnose Refusal.Native_posture_not_permitted with
  | Registry.Turn_configuration_error { code; field = None; _ },
    _, Status_blocker.Blocked_by_turn_configuration_error ->
    Alcotest.(check string) "a requested posture needs a configuration change"
      (Refusal.to_wire Refusal.Native_posture_not_permitted) code
  | _ -> Alcotest.fail "a prohibited posture was reported as a provider outage"
;;

let test_registry_failure_reason_preserves_typed_configuration_error () =
  let classify core_error =
    let raw_error = Agent_core.Error.to_string core_error in
    let terminal = Legacy.of_failure ~raw_error core_error in
    Unified_types.registry_failure_reason_of_terminal_reason
      ~core_error
      terminal
      ~raw_error ~terminal_error_origin:Unified_types.Terminal_error_not_from_a_candidate
  in
  let missing_env =
    Agent_core.Error.Config
      (Agent_core.Error.MissingEnvVar { var_name = "OLLAMA_CLOUD_API_KEY" })
  in
  (match classify missing_env with
  | Some (Registry.Turn_configuration_error { code; field; detail }) ->
    Alcotest.(check string) "configuration code" "missing_env_var" code;
    Alcotest.(check (option string))
      "configuration field"
      (Some "OLLAMA_CLOUD_API_KEY")
      field;
    Alcotest.(check string)
      "configuration detail"
      "required environment variable is missing"
      detail
  | Some other ->
    Alcotest.failf
      "expected Turn_configuration_error, got %s"
      (Registry.failure_reason_to_string other)
  | None -> Alcotest.fail "expected typed configuration failure reason");
  let secret = "must-not-reach-health" in
  let sensitive =
    Agent_core.Error.Config
      (Agent_core.Error.SensitiveValueInConfig { detail = secret })
  in
  (match classify sensitive with
   | Some (Registry.Turn_configuration_error { code; detail; _ }) ->
     Alcotest.(check string)
       "sensitive configuration code"
       "sensitive_value_in_config"
       code;
     Alcotest.(check string)
       "sensitive detail is redacted"
       "configuration contains a sensitive inline value"
       detail;
     Alcotest.(check bool)
       "raw sensitive detail is absent"
       false
       (String_util.contains_substring detail secret)
   | Some other ->
     Alcotest.failf
       "expected sensitive Turn_configuration_error, got %s"
       (Registry.failure_reason_to_string other)
   | None -> Alcotest.fail "expected sensitive configuration failure reason");
  let unsupported =
    Agent_core.Error.Config
      (Agent_core.Error.UnsupportedProvider { detail = secret })
  in
  (match classify unsupported with
   | Some (Registry.Turn_configuration_error { code; detail; _ }) ->
     Alcotest.(check string)
       "unsupported provider code"
       "unsupported_provider"
       code;
     Alcotest.(check string)
       "unsupported provider detail is redacted"
       "configured provider is unsupported"
       detail
   | Some other ->
     Alcotest.failf
       "expected unsupported-provider Turn_configuration_error, got %s"
       (Registry.failure_reason_to_string other)
   | None -> Alcotest.fail "expected unsupported-provider failure reason");
  let unavailable =
    Runtime_instance.dispatch_credential_error_to_core_error
      (Runtime_instance.Declared_credential_unavailable
         { provider_id = "file-provider"
         ; carrier = Agent_core.Error.FileCredential
         })
  in
  (match classify unavailable with
   | Some (Registry.Turn_configuration_error { code; field; detail }) ->
     Alcotest.(check string)
       "credential unavailable code"
       "credential_unavailable"
       code;
     Alcotest.(check (option string))
       "credential unavailable field"
       (Some "credentials")
       field;
     Alcotest.(check string)
       "credential unavailable safe detail"
       "declared credential carrier is unavailable"
       detail
   | Some other ->
     Alcotest.failf
       "expected credential-unavailable Turn_configuration_error, got %s"
       (Registry.failure_reason_to_string other)
   | None -> Alcotest.fail "expected credential-unavailable failure reason");
  let undeclared =
    Runtime_instance.dispatch_credential_error_to_core_error
      (Runtime_instance.Undeclared_credential { provider_id = "keyed-provider" })
  in
  (match classify undeclared with
   | Some (Registry.Turn_configuration_error { code; field; detail }) ->
     Alcotest.(check string)
       "undeclared credential code"
       "credential_undeclared"
       code;
     Alcotest.(check (option string))
       "undeclared credential field names the block to add"
       (Some "providers.keyed-provider.credentials")
       field;
     Alcotest.(check string)
       "undeclared credential safe detail"
       "provider requires an API key but its runtime row declares no credential; \
        add a credentials block naming the environment variable that holds the key"
       detail
   | Some other ->
     Alcotest.failf
       "expected undeclared-credential Turn_configuration_error, got %s"
       (Registry.failure_reason_to_string other)
   | None -> Alcotest.fail "expected undeclared-credential failure reason");
  let secret = "invalid-config-must-not-reach-operator" in
  let marker_shaped_detail =
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Resumable_cli_session
         { runtime_id = "runtime.marker-injection"
         ; detail = secret
         ; exit_code = None
         })
    |> Agent_core.Error.to_string
  in
  let broad_invalid =
    Agent_core.Error.Config
      (Agent_core.Error.InvalidConfig
         { field = "user_blocks"; detail = marker_shaped_detail })
  in
  (* A field can carry an external JSON key name (Agent_card). Only the name
     is shown, within the preview limit, and a marker-shaped name is not read
     back as an internal error. *)
  let marker_shaped_field =
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Resumable_cli_session
         { runtime_id = "runtime.field-injection"
         ; detail = "field-name"
         ; exit_code = None
         })
    |> Agent_core.Error.to_string
  in
  (match
     classify
       (Agent_core.Error.Config
          (Agent_core.Error.InvalidConfig { field = marker_shaped_field; detail = secret }))
   with
   | Some (Registry.Provider_runtime_error { detail; _ }) ->
     Alcotest.(check bool)
       "a marker-shaped field is shown as a field name"
       true
       (String.starts_with ~prefix:"provider configuration failed (field " detail);
     Alcotest.(check bool)
       "the shown field stays within the preview limit"
       true
       (String.length detail <= 220 + String.length "...");
     Alcotest.(check bool)
       "the free-text detail stays out next to a marker-shaped field"
       false
       (String_util.contains_substring detail secret)
   | Some other ->
     Alcotest.failf
       "a marker-shaped field must stay a runtime error, got %s"
       (Registry.failure_reason_to_string other)
   | None -> Alcotest.fail "expected a runtime error for the marker-shaped field");
  match classify broad_invalid with
  | Some (Registry.Turn_configuration_error _) ->
    Alcotest.fail "broad InvalidConfig was misclassified as terminal configuration"
  | Some (Registry.Provider_runtime_error { detail; _ } as reason) ->
    Alcotest.(check string)
      "broad InvalidConfig keeps its field and redacts its detail"
      "provider configuration failed (field user_blocks)"
      detail;
    let surface =
      (Status_blocker.runtime_blocker_surface_of_failure_reason
          ~latest_receipt:(fun () -> Masc.Keeper_execution_receipt.No_receipt)) reason
      |> Option.get
    in
    Alcotest.(check bool)
      "operator summary excludes raw InvalidConfig detail"
      false
      (String_util.contains_substring (Lazy.force surface.summary) secret)
  | Some other ->
    Alcotest.failf
      "expected redacted Provider_runtime_error, got %s"
      (Registry.failure_reason_to_string other)
  | None -> Alcotest.fail "expected redacted generic failure reason"
;;

let empty_turn_state : Unified_types.turn_state =
  { manifest_seq = 0
  ; last_execution = None
  ; degraded_retry_settled = None
  ; failure_reason = None
    (* [empty_turn_state] is the pre-execution state: no runtime has failed, so
       there is no deferred failover lane to carry. *)
  ; deferred_runtime_lane = None
  ; runtime_attempt_errors = []
  ; lane_terminal_error = None
  }
;;

let test_missing_last_execution_is_typed_error () =
  match
    Unified_types.require_last_execution_for_finalize
      ~keeper_name:"keeper_under_test"
      empty_turn_state
  with
  | Ok _ -> Alcotest.fail "expected missing last_execution to return a typed error"
  | Error (Agent_core.Error.Internal message) ->
    Alcotest.(check string)
      "internal error message"
      "keeper_under_test: last_execution missing at turn finalize"
      message
  | Error err ->
    Alcotest.failf
      "expected Internal error, got %s"
      (Agent_core.Error.to_string err)
;;

let () =
  Alcotest.run
    "keeper_turn_disposition"
    [ ( "round-trip"
      , [ Alcotest.test_case
            "recognised wires round-trip exactly"
            `Quick
            test_round_trip_recognised
        ; Alcotest.test_case
            "parametrised payloads land in Unknown (asymmetric)"
            `Quick
            test_round_trip_lossy_payloads
        ] )
    ; ( "of_termination_code projection"
      , [ Alcotest.test_case
            "every runtime variant projects deterministically"
            `Quick
            test_projection
        ; Alcotest.test_case
            "lossy wire does not manufacture typed cause"
            `Quick
            test_lossy_terminal_wire_never_manufactures_typed_cause
        ] )
    ; ( "registry failure reason"
      , [ Alcotest.test_case
            "typed configuration error stays typed"
            `Quick
            test_registry_failure_reason_preserves_typed_configuration_error
        ; Alcotest.test_case "native isolation separates client from request" `Quick
            test_native_isolation_diagnosis
        ] )
    ; ( "turn finalization"
      , [ Alcotest.test_case
            "missing last_execution returns typed Internal"
            `Quick
            test_missing_last_execution_is_typed_error
        ] )
    ]
;;
