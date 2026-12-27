(* A turn that may have left a tool's effect behind asks a person to look at
   it before anything runs again. The ledger, the receipt, the roster, the
   blocker and the attention surface all have to say so. *)

open Test_keeper_terminal_reason_typed_fixture
module Ledger = Masc.Keeper_turn_terminal
module Disposition = Masc.Keeper_turn_disposition

let errors_to_review =
  [ KIE.core_error_of_masc_internal_error fenced_error
  ; KIE.core_error_of_masc_internal_error lost_error
  ; terminal_effect_tool_failure
  ]
;;

let test_ledger_row () =
  List.iter
    (fun error ->
       let wire = Tr.code_of_core_error error in
       let terminal = Ledger.of_failure error in
       let row = Ledger.to_json terminal in
       check "the ledger keeps the typed error's original code"
         (Ledger.code terminal = wire && Json_util.get_string_nonempty row "code" = Some wire);
       check "a turn with a possible tool effect asks for a check before another attempt"
         (Json_util.get_string_nonempty row "next_action" = Some "review_effect_before_retry");
       let decoded = Option.get (Ledger.of_json row) in
       check "review reason and diagnostic code survive the ledger"
         (Disposition.equal terminal.disposition decoded.disposition && Ledger.code decoded = wire
          && decoded.next_action = terminal.next_action);
       let fields = Yojson.Safe.Util.to_assoc row in
       check "duplicate review reason is not authoritative"
         (Ledger.of_json (`Assoc (("effect_review_reason", `String "unknown") :: fields)) = None);
       check "a conflicting diagnostic is not a typed review"
         (Ledger.of_json (`Assoc (("code", `String "success") :: List.remove_assoc "code" fields)) = None);
       let contradictory =
         ("code", `String "success") :: ("disposition", `String "success")
         :: (fields |> List.remove_assoc "code" |> List.remove_assoc "disposition")
       in
       check "a review cannot bless two matching success labels"
         (Ledger.of_json (`Assoc contradictory) = None);
       check "an action on a success row cannot establish a review"
         (Ledger.of_json (`Assoc (List.remove_assoc "effect_review_reason" contradictory)) = None);
       check "a persisted code alone cannot confer typed replay authority"
         (not (Disposition.equal terminal.disposition (Disposition.of_wire wire))))
    errors_to_review
;;

let test_ledger_refuses_rows_that_disagree () =
  List.iter
    (fun fields -> check "two labels that disagree give no verdict" (Ledger.of_json (`Assoc fields) = None))
    [ [ "code", `String "success"; "disposition", `String "checkpoint" ]
    ; [ "code", `String "success"; "code", `String "checkpoint" ]
    ; [ "disposition", `String "success"; "disposition", `String "checkpoint" ]
    ]
;;

let test_a_provider_failure_is_not_a_review () =
  let ordinary =
    Ledger.of_failure
      (Agent_core.Error.Api (Agent_core.Retry.Overloaded { message = "server busy" }))
  in
  check "the next step is the error itself" (ordinary.next_action = Some "inspect_latest_error")
;;

(* A failed tool can outlive the provider attempt. While the registry still
   has the typed failure, its decision must survive an unavailable or older
   receipt, including when the next turn will wake on its own. *)
let check_review_on_every_surface error =
  let module K = Masc.Keeper_unified_turn_types in
  let module B = Masc.Keeper_status_bridge_blocker in
  let module Status = Masc.Keeper_status_bridge in
  let module A = Masc.Keeper_attention_reason in
  let raw_error = Agent_core.Error.to_string error in
  let terminal = Masc.Keeper_turn_terminal.of_failure error in
  let reason =
    K.registry_failure_reason_of_terminal_reason
      ~core_error:error terminal ~raw_error
      ~terminal_error_origin:(K.Terminal_error_from { runtime_id = "runtime-1"; attempt = 1 })
    |> Option.get
  in
  let label = Tr.code_of_core_error error in
  check ("the roster preserves the effect review for " ^ label)
    (Masc.Keeper_tool_surface_ops.keeper_failure_cause reason = "effect_review_required");
  let blocker =
    B.runtime_blocker_surface_of_failure_reason
      ~latest_receipt:(fun () -> failwith "a typed failure needs no receipt read") reason
    |> Option.get
  in
  check ("the blocker preserves the effect review for " ^ label)
    (B.runtime_blocker_class_to_string blocker.blocker_class = "effect_review_required");
  let meta = keeper_meta "effect-fixture" in
  List.iter
    (fun disposition ->
       let attention =
         Status.attention_of_surface_reading
           ~disposition ~keepalive_running:true ~meta (Some blocker)
           (Status.Approval_queue_ready 0)
       in
       check ("a person checks the effect for " ^ label)
         (Option.map A.to_wire attention = Some "effect_review_required"
          && Option.map A.next_human_action attention = terminal.next_action))
    [ None; Some (R.Disp_retry_later, R.Reason_provider_runtime_error)
    ; Some (R.Disp_pass, R.Reason_healthy) ]
;;

(* The terminal tool can succeed before the pipeline loses the durable
   acknowledgement. *)
let lost_acknowledgement effect_disposition =
  let module E = Agent_core.Error in
  let module T = Agent_core.Tool_contract in
  let invocation =
    T.Invocation.create
      ~tool_use_id:"artifact-1"
      ~turn:1
      ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1; execution_mode = T.Serial }
      ~completion:(T.Terminal_after_success (E.terminal_effect_disposition effect_disposition))
  in
  E.Agent
    (E.TerminalToolDurabilityFailed
       { invocation; effect_disposition; detail = "receipt persistence failed" })
;;

let lost_acknowledgements =
  List.map
    (fun (effect_disposition, suffix) ->
       ( lost_acknowledgement effect_disposition
       , "agent_error_terminal_tool_durability_failed:tool_use_id=artifact-1,effect_disposition="
         ^ suffix ))
    [ Agent_core.Error.proven_post_terminal_effect, "proven_post_effect"
    ; Agent_core.Error.unknown_terminal_effect, "effect_outcome_unknown"
    ]
;;

let test_every_surface () =
  List.iter
    check_review_on_every_surface
    (errors_to_review @ List.map fst lost_acknowledgements)
;;

(* A runtime switch earlier in the turn says nothing about the write whose
   acknowledgement was lost. *)
let test_a_lost_acknowledgement () =
  List.iter
    (fun (error, code) ->
       let terminal = Ledger.of_failure error in
       Alcotest.(check string) "the ledger names the call and its effect" code (Ledger.code terminal);
       check
         "the ledger row reads back as the same review"
         (Option.exists
            (fun (read : Ledger.t) -> Disposition.equal read.disposition terminal.disposition)
            (Ledger.of_json (Ledger.to_json terminal)));
       List.iter
         (fun (degraded_retry_applied, runtime_fallback_applied) ->
            let row =
              R.to_json
                { base_receipt with
                  terminal_reason = Tr.Failed error
                ; runtime_outcome = R.Runtime_failed
                ; degraded_retry_applied
                ; runtime_fallback_applied
                }
            in
            check
              "the receipt asks for the effect to be checked"
              (R.receipt_operator_disposition row
               = Some (R.Disp_effect_review_required, R.Reason_terminal_effect_failed));
            Alcotest.(check (option string))
              "the receipt keeps the failed invocation and its effect"
              (Some code)
              (Json_util.get_string_nonempty row "terminal_reason_code"))
         [ None, false; None, true; Some applied_lane, false ])
    lost_acknowledgements
;;

(* The receipt row writes the review under the same word as the error. *)
let test_receipt_row () =
  List.iter
    (fun (error, kind) ->
       let row =
         R.to_json
           { base_receipt with
             terminal_reason = Tr.Failed (KIE.core_error_of_masc_internal_error error)
           ; runtime_outcome = R.Runtime_failed
           }
       in
       let field = Json_util.get_string row in
       Alcotest.(check (option string))
         "disposition"
         (Some "effect_review_required")
         (field "operator_disposition");
       Alcotest.(check (option string)) "reason" (Some kind) (field "operator_disposition_reason");
       Alcotest.(check (option string)) "code" (Some kind) (field "terminal_reason_code"))
    [ fenced_error, KIE.provider_attempt_effect_fenced_kind
    ; lost_error, KIE.tool_correction_lost_kind
    ]
;;

let test_a_receipt_does_not_settle_a_live_review () =
  let intervention = R.Review_effect Tr.Terminal_effect_failed in
  let prior = R.intervention_disposition intervention in
  let actions ?(active = true) (receipt : R.t) =
    let trace_id = receipt.trace_id in
    let trace = Result.get_ok (Keeper_id.Trace_id.of_string trace_id) in
    let observation : R.latest_observation =
      { row = Some (R.observe_row (R.to_json receipt))
      ; diagnosis = Ok (lazy (failwith "action selection does not need a second read")) }
    in
    let result = R.operator_actions ~trace_id
        ~turn:(During { number = 1; started_at = 0. })
        ?failure_precedes_turn:(if active then Some (trace, 1) else None)
        ~intervention:(if active then Some intervention else None) observation
    in
    check "history always keeps the writer's verdict"
      (result.recorded = Some (R.operator_disposition receipt));
    result
  in
  let failed error =
    { base_receipt with terminal_reason = Tr.Failed error; runtime_outcome = R.Runtime_failed }
  in
  let quota = failed (Agent_core.Error.Api (Agent_core.Retry.RateLimited
      { message = "quota"; retry_after = None })) in
  let waiting = failed (KIE.core_error_of_masc_internal_error
      (KIE.Provider_paths_waiting { runtime_id = "pending"; release_at = 1_700_000_300. })) in
  let completed = { base_receipt with outcome = `Ok } in
  List.iter (fun receipt ->
    let decision = actions receipt in
    check "receipts cannot acknowledge a live effect on their own"
      (decision.receipt_current && decision.effective = Some prior
       && decision.report = Active_report intervention))
    [ quota; waiting
    ; { waiting with degraded_retry_deferred =
          Some { EC.next_runtime = "runtime-2"; fallback_reason = EC.Provider_release_wait } }
    ; failed (Agent_core.Error.Config (Agent_core.Error.MissingEnvVar { var_name = "X" }))
    ; completed; { completed with runtime_outcome = Runtime_not_dispatched } ];
  let superseding = failed (KIE.core_error_of_masc_internal_error lost_error) in
  let updated = actions superseding in
  check "a later tool effect supplies its own cause"
    (updated.report = Superseded_by_receipt
     && updated.effective = Some (R.Disp_effect_review_required, R.Reason_tool_correction_lost));
  check "a committed reset releases the earlier review"
    ((actions ~active:false completed).effective = Some (R.Disp_pass, R.Reason_healthy))
;;

let test_an_empty_turn_needs_a_review_only_with_an_effect () =
  let scope = "empty-turn" in
  let cause =
    KIE.Fenced_masc
      (KIE.Accept_rejected
         { scope; model = None; reason_kind = Some KIE.Accept_no_usable_progress
         ; response_shape = Some KIE.Accept_response_empty; stop_reason = None
         ; reason = "empty assistant turn" })
  in
  List.iter (fun (effect_disposition, review) ->
    let error = KIE.core_error_of_masc_internal_error
      (KIE.Provider_attempt_effect_fenced { runtime_id = scope; effect_disposition; cause }) in
    let terminal = Masc.Keeper_turn_terminal.of_failure error in
    let receipt = { base_receipt with terminal_reason = Tr.Failed error } in
    let expected =
      if review then R.Disp_effect_review_required, R.Reason_provider_attempt_effect_fenced
      else R.Disp_retry_later, R.Reason_transient_runtime_retry
    in
    check "receipt and ledger share the empty-turn effect evidence"
      (R.operator_disposition receipt = expected
       && (terminal.next_action = Some Masc.Keeper_turn_disposition.effect_review_action) = review))
    Keeper_provider_attempt_effect_core.[ No_effect_observed, false; Effect_attempted, true
                                       ; Observation_unavailable, true ]
;;

(* A fence's raw error is a JSON envelope with the cause last. The status
   surface kept only a prefix of it, so a Keeper that failed on a transport
   error showed [kind]/[runtime_id]/[effect_disposition] and no cause. *)
let test_the_registry_names_the_cause () =
  let cause_message =
    "Provider 'muse_serve' reported an error (modelError): Muse Code turn \
     failed: transport error: error sending request for url \
     (https://api.meta.ai/v1/responses) (after 4 provider attempts)"
  in
  let core =
    Keeper_request_failure_core.of_core_error
      (Agent_core.Error.Provider
         (Llm_provider.Error.ParseError { detail = cause_message }))
  in
  let fenced =
    Keeper_internal_error.Provider_attempt_effect_fenced
      { runtime_id = "muse_d242bc1a.muse-spark-1.3_75bc5a82"
      ; effect_disposition = Keeper_provider_attempt_effect_core.Observation_unavailable
      ; cause = Keeper_internal_error.Fenced_core core
      }
  in
  let core_error = Keeper_internal_error.core_error_of_masc_internal_error fenced in
  let raw_error = Agent_core.Error.to_string core_error in
  (* The expected line is built from the typed cause and disposition, so the
     check compares values rather than looking for a word inside a sentence. *)
  let expected_summary =
    Printf.sprintf
      "effect_disposition=%s; %s"
      (Keeper_provider_attempt_effect_core.to_string
         Keeper_provider_attempt_effect_core.Observation_unavailable)
      (Keeper_request_failure_core.summary core)
  in
  let prefix_preview = Masc.Keeper_types_profile.short_preview raw_error in
  check
    "fixture: the raw envelope is longer than the preview limit"
    (String.length raw_error > 220);
  check
    "the fenced summary is the typed disposition and cause"
    (Keeper_internal_error.fenced_attempt_summary fenced = Some expected_summary);
  let terminal = Masc.Keeper_turn_terminal.of_failure core_error in
  (match
     Masc.Keeper_unified_turn_types.registry_failure_reason_of_terminal_reason
       ~core_error terminal ~raw_error ~terminal_error_origin:Masc.Keeper_unified_turn_types.Terminal_error_not_from_a_candidate
   with
   | Some (Masc.Keeper_registry.Turn_effect_review { detail; code; _ }) ->
     check
       "a fenced attempt's registry detail is its typed summary"
       (String.equal detail (Masc.Keeper_types_profile.short_preview expected_summary));
     check
       "a fenced attempt's registry detail is no longer the prefix of the raw envelope"
       (not (String.equal detail prefix_preview));
     check
       "a fenced attempt keeps its typed code"
       (String.equal code "provider_attempt_effect_fenced")
   | Some _ | None -> check "a fenced attempt calls for effect review" false);
  (* Only fences take the cause-first path: every other error keeps the
     preview of its raw error. *)
  check
    "a non-fence masc error has no fenced summary"
    (Keeper_internal_error.fenced_attempt_summary
       (Keeper_internal_error.Receipt_persistence_failed { detail = "disk full" })
     = None)
;;

let suites =
  let case name run = Alcotest.test_case name `Quick run in
  [ ( "a tool effect to review"
    , [ case "the ledger row" test_ledger_row
      ; case "rows that disagree" test_ledger_refuses_rows_that_disagree
      ; case "a provider failure is not one" test_a_provider_failure_is_not_a_review
      ; case "the receipt row" test_receipt_row
      ; case "every surface asks for it" test_every_surface
      ; case "a lost acknowledgement" test_a_lost_acknowledgement
      ; case "a receipt does not settle it" test_a_receipt_does_not_settle_a_live_review
      ; case
          "an empty turn needs one only with an effect"
          test_an_empty_turn_needs_a_review_only_with_an_effect
      ; case "the registry names the cause" test_the_registry_names_the_cause
      ] )
  ]
;;
