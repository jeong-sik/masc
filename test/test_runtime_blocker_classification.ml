(** Check the operator action assigned to each blocker and the information
    carried by typed provider failures and agent errors. *)

open Alcotest
module Kmc = Masc.Keeper_meta_contract
open Kmc

module KSB = Masc.Keeper_status_bridge_blocker
module Reg = Masc.Keeper_registry

(* ── Provider runtime record classification ────────────────────── *)

let provider_runtime_surface_exn
      ?(detail = "provider runtime failed")
      ?(runtime_id = Some "r")
      ~reason
      ~code
      ()
  =
  let failure_reason =
    Reg.Provider_runtime_error
      { code
      ; detail
      ; runtime_id
      ; agent_core_timeout = None
      ; fenced_empty_turn_runtime = None
      ; reason
      }
  in
  match (KSB.runtime_blocker_surface_of_failure_reason
      ~latest_receipt:(fun () -> Masc.Keeper_execution_receipt.No_receipt)) failure_reason with
  | Some surface -> surface
  | None ->
    fail "runtime_blocker_surface_of_failure_reason returned None for Provider_runtime_error"
;;

(* This used to assert the fall-through: a Provider_runtime_error carrying a
   typed exhaustion reason still came out labelled "provider_runtime_error",
   even with a code that spelled the exhaustion out. That is what made the
   status bridge's runtime_exhausted arm unreachable (#30447) — the registry
   wraps exhaustion in this constructor and the reason was being dropped. *)
let test_typed_provider_reason_reaches_runtime_exhausted () =
  let surface =
    provider_runtime_surface_exn
      ~reason:(Some Connection_refused)
      ~code:"runtime_exhausted_connection_refused"
      ()
  in
  check string
    "a typed exhaustion reason is not flattened into the provider catch-all"
    "runtime_exhausted"
    (KSB.runtime_blocker_class_to_string surface.KSB.blocker_class)
;;

let test_reason_none_provider_error_falls_through () =
  let surface =
    provider_runtime_surface_exn ~reason:None ~code:"provider_error"
      ()
  in
  check string
    "reason=None provider error -> provider_runtime_error catch-all"
    "provider_runtime_error"
    (KSB.runtime_blocker_class_to_string surface.KSB.blocker_class)
;;

(* A typed provider code that is not a timeout retains the boundary's
   code and detail in the operator summary. *)
let test_typed_provider_code_summary_is_the_record () =
  let code = "provider_error_reported:rpc_error" in
  let detail = "The provider reported that the RPC request failed." in
  let surface = provider_runtime_surface_exn ~reason:None ~code ~detail () in
  check string "class" "provider_runtime_error" (KSB.runtime_blocker_class_to_string surface.KSB.blocker_class);
  check string "the summary names the runtime that failed"
    (Printf.sprintf "Provider runtime error from r (%s): %s" code detail)
    (Lazy.force surface.KSB.summary)
;;

(* A record written without a runtime names none: the summary keeps the
   bare code-and-detail sentence. *)
let test_typed_provider_code_summary_without_runtime () =
  let code = "provider_error_reported:rpc_error" in
  let detail = "The provider reported that the RPC request failed." in
  let surface =
    provider_runtime_surface_exn ~runtime_id:None ~reason:None ~code ~detail ()
  in
  check string "the summary without a runtime is code and detail"
    (Printf.sprintf "Provider runtime error (%s): %s" code detail)
    (Lazy.force surface.KSB.summary)
;;

let test_provider_timeout_catch_all_stays_provider_runtime_error () =
  let surface =
    provider_runtime_surface_exn
      ~reason:None
      ~code:"provider_error_timeout:http_operation"
      ~detail:
        "Provider 'unknown' timeout phase=http_operation: HTTP operation exceeded wall-clock timeout"
      ()
  in
  check string
    "provider timeout catch-all remains provider_runtime_error"
    "provider_runtime_error"
    (KSB.runtime_blocker_class_to_string surface.KSB.blocker_class)
;;

let test_provider_timeout_detail_without_code_does_not_map_to_turn_timeout () =
  let surface =
    provider_runtime_surface_exn
      ~reason:None
      ~code:"provider_error"
      ~detail:
        "Provider 'unknown' timeout phase=http_operation: HTTP operation exceeded wall-clock timeout"
      ()
  in
  check
    string
    "detail-only timeout text is not trusted"
    "provider_runtime_error"
    (KSB.runtime_blocker_class_to_string surface.KSB.blocker_class)
;;

let test_masc_accept_rejected_provider_record_does_not_reparse_detail () =
  let accept_error =
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Accept_rejected
         { scope = "runpod_fable5.gemma4-coder-fable5"
         ; model = Some "runtime"
         ; reason_kind = Some Keeper_internal_error.Accept_no_usable_progress
         ; response_shape = Some Keeper_internal_error.Accept_response_empty
         ; stop_reason = None
         ; reason = "shape=empty; stop_reason=end_turn"
         })
  in
  let surface =
    provider_runtime_surface_exn
      ~reason:None
      ~code:"accept_rejected"
      ~detail:(Agent_core.Error.to_string accept_error)
      ()
  in
  check string
    "provider runtime detail is not reparsed"
    "provider_runtime_error"
    (KSB.runtime_blocker_class_to_string surface.KSB.blocker_class)
;;

(* ── Agent_core agent_error decision (#38940 review) ────────────── *)

(* Every [Agent_core.Error.agent_error] constructor is decided here, on the
   live path: [classify_masc_internal_error] is what turns a core error into a
   typed internal error, and so into a runtime blocker. The match below has no
   catch-all, so a constructor added to agent core fails to compile until
   someone decides whether it reaches the operator as a typed internal error
   ([true]) or only through the turn receipt ([false]). The test then holds
   the live function to that decision. *)
let reaches_typed_internal_error : Agent_core.Error.agent_error -> bool = function
  | Agent_core.Error.TerminalToolEffectFailed _
  | Agent_core.Error.TerminalToolDurabilityFailed _ -> true
  | Agent_core.Error.UnrecognizedStopReason _
  | Agent_core.Error.ToolRoundLimitExceeded _
  | Agent_core.Error.HookExecutionFailed _
  | Agent_core.Error.InputRequired _ -> false
;;

let one_of_each_agent_error : Agent_core.Error.agent_error list =
  let module E = Agent_core.Error in
  let invocation =
    Agent_core.Tool_contract.Invocation.create
      ~tool_use_id:"tool-durable"
      ~turn:3
      ~schedule:
        { planned_index = 1
        ; batch_index = 0
        ; batch_size = 1
        ; execution_mode = Agent_core.Tool_contract.Serial
        }
      ~completion:
        (Agent_core.Tool_contract.Terminal_after_success
           Agent_core.Tool_contract.Effect_outcome_unknown)
  in
  [ E.UnrecognizedStopReason { reason = "abrupt" }
  ; E.ToolRoundLimitExceeded { rounds = 9; limit = 8 }
  ; E.HookExecutionFailed
      { hook_name = "post_tool_use"
      ; stage = "execute"
      ; tool_name = Some "Execute"
      ; tool_use_id = Some "tool-1"
      ; detail = "hook failed"
      }
  ; E.TerminalToolEffectFailed
      { tool_use_id = "tool-terminal"
      ; effect_disposition = E.proven_post_terminal_effect
      ; detail = "terminal effect failed"
      }
  ; E.TerminalToolDurabilityFailed
      { invocation
      ; effect_disposition = E.unknown_terminal_effect
      ; detail = "receipt persistence failed"
      }
  ; E.InputRequired
      { request_id = "req-1"
      ; participant_name = Some "user"
      ; question = "What should I do?"
      ; schema = None
      ; timeout_s = None
      ; created_at = 0.0
      }
  ]
;;

let test_agent_errors_follow_their_decision () =
  List.iter
    (fun agent_error ->
       let expected = reaches_typed_internal_error agent_error in
       let actual =
         Option.is_some
           (Keeper_internal_error.classify_masc_internal_error (Agent_core.Error.Agent agent_error))
       in
       check
         bool
         (Agent_core.Error.to_string (Agent_core.Error.Agent agent_error))
         expected
         actual)
    one_of_each_agent_error
;;

(* ── One fault verdict for every Keeper surface ───────────────── *)

module Rcpt = Masc.Keeper_execution_receipt

let surface blocker_class =
  { KSB.blocker_class
  ; headline = "kind of fault"
  ; summary = lazy "cause sentence"
  ; diagnostic = None
  }
;;

let attention_json ?disposition ?(wakes_on_its_own = true) blocker =
  KSB.attention_of_blocker ~disposition ~wakes_on_its_own blocker
  |> KSB.attention_to_yojson
  |> Yojson.Safe.to_string
;;

let clear_json = {|{"state":"clear"}|}
let retrying_json = {|{"state":"retrying"}|}
let blocked_json = {|{"state":"blocked","summary":"cause sentence"}|}

let classes_owned_by owner =
  List.filter (fun c -> KSB.owner_of_class c = owner) KSB.all_of_runtime_blocker_class
  |> List.map KSB.runtime_blocker_class_to_string
  |> List.sort String.compare
;;

(* Who ends each class, spelled out so a change to the policy shows up as a
   change to these lists. *)
let test_who_ends_each_class () =
  let check_owner label expected owner =
    check (list string) label (List.sort String.compare expected) (classes_owned_by owner)
  in
  check_owner "nobody: a person stopped the turn"
    [ "operator_interrupt" ] KSB.Owner_nobody;
  check_owner "the next attempt"
    [ "turn_failures"; "provider_runtime_error" ]
    KSB.Owner_next_attempt;
  check_owner "a person"
    [ "heartbeat_failures"; "runtime_exhausted"; "effect_review_required"
    ; "turn_configuration_error"; "fiber_unresolved"; "exception"; "sandbox_lane_failed" ]
    KSB.Owner_person;
  List.iter
    (fun blocker_class ->
       let expected =
         match KSB.owner_of_class blocker_class with
         | KSB.Owner_nobody -> clear_json
         | KSB.Owner_next_attempt -> retrying_json
         | KSB.Owner_person -> blocked_json
       in
       check string
         (KSB.runtime_blocker_class_to_string blocker_class)
         expected
         (attention_json (Some (surface blocker_class))))
    KSB.all_of_runtime_blocker_class
;;

let test_no_blocker_is_clear () =
  check string "no blocker" clear_json (attention_json None);
  check string "no blocker, whatever the receipt says" clear_json
    (attention_json
       ~disposition:(Rcpt.Disp_operator_action_required, Rcpt.Reason_config_invalid)
       None)
;;

(* The newest receipt keeps a retryable fault red when only a person ends
   it, or when it says the runtime is spent: a turn that stopped with every
   attempt spent reaches the registry as a plain provider error. *)
let test_the_receipt_keeps_a_retryable_fault_red () =
  let provider = Some (surface KSB.Blocked_by_provider_runtime_error) in
  List.iter
    (fun (label, disposition, expected) ->
       check string label expected (attention_json ~disposition provider))
    [ ( "transient retry", (Rcpt.Disp_retry_later, Rcpt.Reason_transient_runtime_retry)
      , retrying_json )
    ; ( "fallback to the next runtime"
      , (Rcpt.Disp_fail_open_next_runtime, Rcpt.Reason_runtime_fallback)
      , retrying_json )
    ; ( "spent runtime", (Rcpt.Disp_fail_open_next_runtime, Rcpt.Reason_runtime_exhausted)
      , blocked_json )
    ; ( "operator action", (Rcpt.Disp_operator_action_required, Rcpt.Reason_config_invalid)
      , blocked_json )
    ; ( "effect review"
      , (Rcpt.Disp_effect_review_required, Rcpt.Reason_provider_attempt_effect_fenced)
      , blocked_json )
    ; "unknown", (Rcpt.Disp_unknown, Rcpt.Reason_unmapped_runtime_state), blocked_json
    ]
;;

(* A paused Keeper, or one whose keepalive is off, does not retry on its
   own, so its retryable fault is not said to be retrying. A fault a person
   ends stays red either way. *)
let test_a_still_keeper_is_not_retrying () =
  check string "provider fault, still Keeper" clear_json
    (attention_json ~wakes_on_its_own:false
       (Some (surface KSB.Blocked_by_provider_runtime_error)));
  check string "configuration fault, still Keeper" blocked_json
    (attention_json ~wakes_on_its_own:false
       (Some (surface KSB.Blocked_by_turn_configuration_error)))
;;

let test_surface_and_blocker_attention_agree_on_active_keepers () =
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
            [ "name", `String "pulse-ssot"
            ; "trace_id", `String "trace-pulse-ssot"
            ])
    with
    | Ok meta -> { meta with paused = false }
    | Error err -> failf "meta_of_json_fixture failed: %s" err
  in
  let dispositions =
    [ None
    ; Some (Rcpt.Disp_retry_later, Rcpt.Reason_provider_runtime_error)
    ; Some (Rcpt.Disp_fail_open_next_runtime, Rcpt.Reason_degraded_retry)
    ; Some (Rcpt.Disp_fail_open_next_runtime, Rcpt.Reason_runtime_exhausted)
    ; Some (Rcpt.Disp_operator_action_required, Rcpt.Reason_provider_runtime_error)
    ; Some (Rcpt.Disp_effect_review_required, Rcpt.Reason_provider_attempt_effect_fenced)
    ; Some (Rcpt.Disp_unknown, Rcpt.Reason_unmapped_runtime_state)
    ]
  in
  let blockers =
    None :: List.map (fun c -> Some (surface c)) KSB.all_of_runtime_blocker_class
  in
  List.iter
    (fun disposition ->
       List.iter
         (fun blocker ->
            let surface_attention =
              Masc.Keeper_status_bridge.attention_of_surface_reading
                ~disposition
                ~keepalive_running:true
                ~meta
                blocker
                (Masc.Keeper_status_bridge.Approval_queue_ready 0)
            in
            let blocker_blocked =
              match KSB.attention_of_blocker ~disposition ~wakes_on_its_own:true blocker with
              | KSB.Attention_blocked _ -> true
              | KSB.Attention_clear | KSB.Attention_retrying -> false
            in
            let label =
              Printf.sprintf
                "blocker=%s disp=%s"
                (match blocker with
                 | None -> "none"
                 | Some s -> KSB.runtime_blocker_class_to_string s.blocker_class)
                (match disposition with
                 | None -> "none"
                 | Some (k, r) ->
                   Rcpt.operator_disposition_kind_to_string k
                   ^ "/"
                   ^ Rcpt.operator_disposition_reason_to_string r)
            in
            check bool label blocker_blocked (Option.is_some surface_attention))
         blockers)
    dispositions
;;

(* ── One fault, two readers ────────────────────────────────────── *)

(* A fault copies what a provider, a tool or the Keeper said into its detail,
   its code, a runtime's id, a field's name and an endpoint. Who may read the
   Keeper gets those words. Another reader learns the kind of the fault. *)
let test_a_fault_keeps_its_words_from_an_outsider () =
  let said = "the tide table hid under the third lamp" in
  let holds_it text = String_util.contains_substring text said in
  let words (blocker : KSB.runtime_blocker_surface) =
    Lazy.force blocker.summary :: Option.to_list (KSB.runtime_blocker_signature blocker)
  in
  let shown attention = Yojson.Safe.to_string (KSB.attention_to_yojson attention) in
  let failed_turn () =
    Rcpt.Latest_receipt
      { Rcpt.latest_outcome = `Error
      ; latest_terminal_reason_code = said
      ; latest_error_message = Some said
      ; latest_ended_at = "2026-01-01T00:00:00Z"
      ; latest_runtime_lane = Rcpt.Runtime_lane_unreadable { turn = None; field = said }
      }
  in
  let blocked_by reason =
    match KSB.runtime_blocker_surface_of_failure_reason ~latest_receipt:failed_turn reason with
    | Some blocker -> blocker
    | None -> fail "the fault blocks nothing"
  in
  let provider ?agent_core_timeout ?reason ?fenced_empty_turn_runtime () =
    blocked_by
      (Reg.Provider_runtime_error
         { code = said
         ; detail = said
         ; runtime_id = Some said
         ; agent_core_timeout
         ; reason
         ; fenced_empty_turn_runtime
         })
  in
  let timeout =
    { Masc.Keeper_turn_terminal_code.source = Masc.Keeper_turn_terminal_code.Agent_core_api
    ; phase = None
    }
  in
  List.iter
    (fun (fault, blocker) ->
       let outside = KSB.runtime_blocker_without_words blocker in
       let attention =
         KSB.attention_of_blocker
           ~disposition:
             (Some (Rcpt.Disp_operator_action_required, Rcpt.Reason_provider_runtime_error))
           ~wakes_on_its_own:true
           (Some blocker)
       in
       check bool (fault ^ ": the Keeper's reader gets the words") true
         (List.exists holds_it (words blocker));
       check bool (fault ^ ": and in its attention") true (holds_it (shown attention));
       check (list string) (fault ^ ": another reader does not") []
         (List.filter holds_it (words outside));
       check bool (fault ^ ": nor in its attention") false
         (holds_it (shown (KSB.attention_without_words attention)));
       check string (fault ^ ": the kind of the fault stays")
         (KSB.runtime_blocker_class_to_string blocker.KSB.blocker_class)
         (KSB.runtime_blocker_class_to_string outside.KSB.blocker_class))
    [ "failed turns", blocked_by (Reg.Turn_consecutive_failures 3)
    ; "spent runtime", provider ~reason:Connection_refused ()
    ; "empty turn", provider ~fenced_empty_turn_runtime:said ()
    ; "provider timeout", provider ~agent_core_timeout:timeout ()
    ; "provider error", provider ()
    ; ( "effect review"
      , blocked_by
          (Reg.Turn_effect_review
             { reason = Keeper_terminal_reason.Terminal_effect_failed
             ; code = said
             ; runtime_id = Some said
             ; detail = said
             }) )
    ; ( "configuration"
      , blocked_by
          (Reg.Turn_configuration_error { code = said; field = Some said; detail = said }) )
    ; "exception", blocked_by (Reg.Exception said)
    ; ( "execution lane"
      , KSB.runtime_blocker_surface_of_lane_failure ~endpoint:said ~detail:said )
    ]
;;

(* ── Runner ────────────────────────────────────────────────────── *)

let () =
  Alcotest.run
    "runtime_blocker_classification"
    [ ( "provider_runtime_record"
      , [ test_case "typed reason reaches runtime_exhausted" `Quick
            test_typed_provider_reason_reaches_runtime_exhausted
        ; test_case "reason=None provider error falls through" `Quick
            test_reason_none_provider_error_falls_through
        ; test_case "a typed provider code is summarised as its own record" `Quick
            test_typed_provider_code_summary_is_the_record
        ; test_case "a typed provider code without runtime omits from" `Quick
            test_typed_provider_code_summary_without_runtime
        ; test_case "provider timeout catch-all stays provider runtime" `Quick
            test_provider_timeout_catch_all_stays_provider_runtime_error
        ; test_case
            "provider timeout detail without code stays provider runtime"
            `Quick
            test_provider_timeout_detail_without_code_does_not_map_to_turn_timeout
        ; test_case "provider runtime detail is not reparsed" `Quick
            test_masc_accept_rejected_provider_record_does_not_reparse_detail
        ] )
    ; ( "agent_error_decision"
      , [ test_case "every agent_error follows its decision" `Quick
            test_agent_errors_follow_their_decision
        ] )
    ; ( "attention"
      , [ test_case "who ends each class" `Quick test_who_ends_each_class
        ; test_case "no blocker is clear" `Quick test_no_blocker_is_clear
        ; test_case "the receipt keeps a retryable fault red" `Quick
            test_the_receipt_keeps_a_retryable_fault_red
        ; test_case "a still Keeper is not retrying" `Quick
            test_a_still_keeper_is_not_retrying
        ; test_case "surface and blocker attention agree on active Keepers" `Quick
            test_surface_and_blocker_attention_agree_on_active_keepers
        ] )
    ; ( "readers"
      , [ test_case "a fault keeps its words from an outsider" `Quick
            test_a_fault_keeps_its_words_from_an_outsider
        ] )
    ]
;;
