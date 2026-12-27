(* What the receipt tells an operator to do about a turn's end.

   [Keeper_execution_receipt.operator_disposition] matches the typed reason
   and its class. The policy below is a second copy, read off the spelling,
   that shares no code with production: every receipt the classifier can tell
   apart must get the same pair from both. *)

open Test_keeper_terminal_reason_typed_fixture
module Blocker = Masc.Keeper_status_bridge_blocker
module Contract = Masc.Keeper_contract_classifier

(* RFC #52028 §2.3: a connection that did not open waits and is tried again,
   as a dropped one does. A provider timeout, a provider network timeout and a
   provider connect timeout wait the same way. *)
let is_transient_provider_failure terminal_reason =
  String.equal terminal_reason "api_error_timeout"
  || String.equal terminal_reason "api_error_network"
  || String.equal terminal_reason "api_error_connect_failed"
  || String.equal terminal_reason "provider_error_timeout"
  || String.starts_with ~prefix:"provider_error_timeout:" terminal_reason
  || String.equal terminal_reason "provider_error_network:timeout"
  || String.starts_with ~prefix:"provider_error_network:timeout:" terminal_reason
  || String.equal terminal_reason "provider_error_connect_failed:timeout"
;;

let is_rejected_provider_request = function
  | "api_error_invalid_request"
  | "api_error_payment_required"
  | "api_error_not_found"
  | "provider_error_invalid_request"
  | "provider_error_not_found" -> true
  | _ -> false
;;

(* Two predicates, matching the two production classes. Every spelling in
   either set reaches [Disp_operator_action_required]; the reason is what
   tells them apart. *)
let is_config_invalid = function
  | "config_error" -> true
  | wire -> String.starts_with ~prefix:"provider_error_invalid_config:" wire
;;

let is_authorization_refused = function
  | "api_error_auth"
  | "api_error_authorization"
  | "provider_error_auth"
  | "provider_error_authorization" -> true
  | _ -> false
;;

let pair_from_spelling (receipt : R.t)
  : R.operator_disposition_kind * R.operator_disposition_reason
  =
  let terminal_reason = Tr.to_wire receipt.terminal_reason in
  let provider_runtime_failure =
    String.starts_with ~prefix:"api_error_" terminal_reason
    || String.starts_with ~prefix:"provider_error_" terminal_reason
    || String.equal terminal_reason "runtime_connection_closed"
  in
  let config_invalid = is_config_invalid terminal_reason in
  let authorization_refused = is_authorization_refused terminal_reason in
  if String.equal terminal_reason "input_required"
  then R.Disp_pass, R.Reason_input_required
  else if String.equal terminal_reason "runtime_exhausted"
  then R.Disp_fail_open_next_runtime, R.Reason_runtime_exhausted
  else if
    String.equal terminal_reason Keeper_internal_error.incomplete_tool_transcript_kind
  then R.Disp_operator_action_required, R.Reason_transcript_corruption
  else if
    String.equal
      terminal_reason
      Keeper_internal_error.provider_attempt_effect_fenced_kind
  then R.Disp_effect_review_required, R.Reason_provider_attempt_effect_fenced
  else if
    String.equal terminal_reason Keeper_internal_error.tool_correction_lost_kind
  then R.Disp_effect_review_required, R.Reason_tool_correction_lost
  else if
    String.equal terminal_reason "terminal_effect_failed"
    || String.starts_with ~prefix:"terminal_effect_failed:" terminal_reason
  then R.Disp_effect_review_required, R.Reason_terminal_effect_failed
  else if config_invalid
  then R.Disp_operator_action_required, R.Reason_config_invalid
  else if authorization_refused
  then R.Disp_operator_action_required, R.Reason_authorization_refused
  else if
    provider_runtime_failure
    && (Option.is_some receipt.degraded_retry_applied
        || Option.is_some receipt.degraded_retry_deferred)
  then R.Disp_fail_open_next_runtime, R.Reason_degraded_retry
  else if
    provider_runtime_failure
    && (receipt.runtime_fallback_applied
        || receipt.runtime_outcome = R.Runtime_passed_to_next_model)
  then R.Disp_pass_next_model, R.Reason_runtime_fallback
  else if
    provider_runtime_failure
    && is_transient_provider_failure terminal_reason
  then R.Disp_retry_later, R.Reason_transient_runtime_retry
  else if
    provider_runtime_failure
    && is_rejected_provider_request terminal_reason
  then R.Disp_operator_action_required, R.Reason_provider_runtime_error
  else if provider_runtime_failure
  then R.Disp_retry_later, R.Reason_provider_runtime_error
  else if
    String.equal terminal_reason "internal_error"
    || String.equal terminal_reason "internal_unhandled_exception"
    || String.equal terminal_reason "internal_bridge_exception"
    || String.equal terminal_reason "internal_contract_rejected"
    || String.equal terminal_reason "host_stopped_turn"
  then (
    (* The reason is the internal error whatever the lanes did; the kind names
       a next runtime only with a degraded-retry lane on the receipt. *)
    if
      Option.is_some receipt.degraded_retry_applied
      || Option.is_some receipt.degraded_retry_deferred
    then R.Disp_fail_open_next_runtime, R.Reason_internal_error
    else R.Disp_retry_later, R.Reason_internal_error)
  else if
    Option.is_some receipt.degraded_retry_applied
    || Option.is_some receipt.degraded_retry_deferred
  then R.Disp_fail_open_next_runtime, R.Reason_degraded_retry
  else if
    receipt.runtime_fallback_applied
    || receipt.runtime_outcome = R.Runtime_passed_to_next_model
  then R.Disp_pass_next_model, R.Reason_runtime_fallback
  else (
    match receipt.outcome with
    | `Cancelled -> R.Disp_user_cancelled, R.Reason_cancelled
    | `Skipped -> R.Disp_skipped, R.Reason_phase_skipped
    | `Ok when receipt.runtime_outcome = R.Runtime_completed ->
      R.Disp_pass, R.Reason_healthy
    | `Ok when receipt.runtime_outcome = R.Runtime_not_dispatched ->
      R.Disp_pass, R.Reason_healthy
    | _ when String.equal terminal_reason "accept_rejected" ->
      R.Disp_retry_later, R.Reason_accept_rejected
    | _ -> R.Disp_unknown, R.Reason_unmapped_runtime_state)
;;

(* #38402: an official-client session refusal is its own terminal reason, not
   a configuration error. No wildcard: a refusal added later is answered
   here. *)
let pair_of_refusal = function
  | Refusal.Gate_continuation_unresumable
  | Refusal.Gate_context_frontier_missing
  | Refusal.Gate_canonical_context_changed
  | Refusal.Task_reference_unbound ->
    R.Disp_operator_action_required, R.Reason_official_client_session_refused
  | Refusal.Claim_held_by_this_process ->
    R.Disp_retry_later, R.Reason_official_client_session_refused
  | Refusal.Continuation_on_other_runtime ->
    R.Disp_fail_open_next_runtime, R.Reason_official_client_session_refused
;;

let ends =
  List.map (fun (_, reason) -> reason, pair_from_spelling) corpus
  @ List.map
      (fun refusal ->
         Tr.Failed (Refusal.core_error refusal), fun (_ : R.t) -> pair_of_refusal refusal)
      Refusal.all
;;

(* A turn can hold both lanes: it took one up, failed there, and deferred
   another. *)
let retry_lanes =
  [ "none", None, None
  ; "applied", Some applied_lane, None
  ; "deferred", None, Some deferred_lane
  ; "both", Some applied_lane, Some deferred_lane
  ]
;;

let runtime_outcomes =
  [ R.Runtime_completed
  ; R.Runtime_failed
  ; R.Runtime_passed_to_next_model
  ; R.Runtime_not_observed
  ; R.Runtime_not_dispatched
  ]

let outcomes = [ `Ok; `Error; `Cancelled; `Skipped ]

let pair_to_string (kind, reason) =
  Printf.sprintf
    "(%s, %s)"
    (R.operator_disposition_kind_to_string kind)
    (R.operator_disposition_reason_to_string reason)
;;

type walk =
  { mismatches : string list
  ; miscounted : string list
      (** receipts where [Disp_unknown] and the unmapped counter disagree *)
  ; attainable : (R.operator_disposition_kind * R.operator_disposition_reason, unit) Hashtbl.t
  }

(* Every end crossed with every field the classifier branches on. *)
let walk =
  lazy
    (let mismatches = ref [] in
     let miscounted = ref [] in
     let attainable = Hashtbl.create (List.length R.all_of_operator_disposition_reason) in
     let unmapped_metric = Keeper_metrics.(to_string ReceiptUnmappedDisposition) in
     let unmapped () = Masc.Otel_metric_store.metric_value_or_zero unmapped_metric () in
     let each axis f = List.iter f axis in
     each ends (fun (terminal_reason, expected) ->
       each outcomes (fun outcome ->
         each runtime_outcomes (fun runtime_outcome ->
           each retry_lanes (fun (lanes, degraded_retry_applied, degraded_retry_deferred) ->
             each [ false; true ] (fun runtime_fallback_applied ->
               let receipt =
                 { base_receipt with
                   terminal_reason
                 ; outcome
                 ; runtime_outcome
                 ; degraded_retry_applied
                 ; degraded_retry_deferred
                 ; runtime_fallback_applied
                 }
               in
               let want = expected receipt in
               let before = unmapped () in
               let got = R.operator_disposition receipt in
               let counted = not (Float.equal before (unmapped ())) in
               let describe () =
                 Printf.sprintf
                   "code=%S out=%s ro=%s lanes=%s fb=%b want=%s got=%s counted=%b"
                   (Tr.to_wire terminal_reason)
                   (R.outcome_kind_to_string outcome)
                   (R.runtime_outcome_to_string runtime_outcome)
                   lanes
                   runtime_fallback_applied
                   (pair_to_string want)
                   (pair_to_string got)
                   counted
               in
               Hashtbl.replace attainable want ();
               if want <> got then mismatches := describe () :: !mismatches;
               if (fst got = R.Disp_unknown) <> counted
               then miscounted := describe () :: !miscounted)))));
     { mismatches = List.rev !mismatches; miscounted = List.rev !miscounted; attainable })
;;

(* How many failing receipts a check spells out. *)
let shown_failures = 10

let check_none label failing =
  Alcotest.(check (list string))
    (Printf.sprintf "%s (%d failing)" label (List.length failing))
    []
    (List.filteri (fun index _ -> index < shown_failures) failing)
;;

let test_every_end_gets_the_expected_pair () =
  check_none "production and the second copy agree" (Lazy.force walk).mismatches
;;

(* A known cause that returned [Disp_unknown] from its own arm would name its
   own reason and count nothing (#38414). *)
let test_unknown_is_counted_as_unmapped () =
  check_none "an unknown disposition is always counted" (Lazy.force walk).miscounted
;;

let test_fields_the_disposition_does_not_read () =
  List.iter
    (fun (wire, terminal_reason) ->
       let receipt = { base_receipt with terminal_reason; outcome = `Ok } in
       let want = R.operator_disposition receipt in
       let same field receipt =
         Alcotest.(check string)
           (wire ^ " with another " ^ field)
           (pair_to_string want)
           (pair_to_string (R.operator_disposition receipt))
       in
       List.iter
         (fun kind ->
            same "error kind" { receipt with error_kind = Some (R.error_kind_of_string kind) })
         [ "config"; "auth"; "api"; "mcp"; "internal"; "provider"; "io" ];
       List.iter
         (fun completion_contract_result ->
            same "completion observation" { receipt with completion_contract_result })
         [ R.Completion_not_dispatched
         ; R.Completion_no_visible_output
         ; R.Completion_response_observed
         ; R.Completion_tool_execution_observed
         ];
       same "current task" { receipt with current_task_id = Some "TASK-1" };
       List.iter
         (fun actionable_signal -> same "world observation" { receipt with actionable_signal })
         [ None; Some Contract.Has_unclaimed_tasks ])
    corpus
;;

let test_a_refusal_names_a_next_runtime_only_when_the_lane_walks_on () =
  List.iter
    (fun refusal ->
       check
         (Refusal.code refusal)
         ((fst (pair_of_refusal refusal) = R.Disp_fail_open_next_runtime)
          = (Refusal.lane_step refusal = Refusal.Next_candidate)))
    Refusal.all
;;

let test_which_ends_page_the_operator () =
  List.iter
    (fun (wire, pages) ->
       let disposition, _ =
         R.operator_disposition
           { base_receipt with
             terminal_reason = Tr.Failed (failure_of wire)
           ; runtime_outcome = R.Runtime_failed
           }
       in
       Alcotest.(check bool) wire pages (R.needs_operator_broadcast disposition))
    [ "config_error", true
    ; "api_error_authorization", true
    ; "incomplete_tool_transcript", true
    ; "api_error_invalid_request", true
    ; KIE.provider_attempt_effect_fenced_kind, true
    ; KIE.tool_correction_lost_kind, true
    ; Tr.code_of_core_error terminal_effect_tool_failure, true
    ; "provider_error_timeout:http_operation", false
    ; "provider_error_parse", false
    ];
  check
    "a turn that completed"
    (not (R.needs_operator_broadcast (fst (R.operator_disposition { base_receipt with outcome = `Ok }))))
;;

(* #59904: an HTTP 400 request rejection without a fallback lane cannot
   succeed by retrying the same runtime, so it keeps the Keeper blocked on
   Pulse. A body the provider could not read is worth another try. *)
let test_a_rejected_request_blocks_the_keeper () =
  let after reason =
    R.operator_disposition
      { base_receipt with
        terminal_reason =
          Tr.Failed
            (Agent_core.Error.Api
               (Agent_core.Retry.InvalidRequest { message = "bad request"; reason }))
      ; runtime_outcome = R.Runtime_failed
      }
  in
  let blocker =
    { Blocker.blocker_class = Blocker.Blocked_by_provider_runtime_error
    ; headline = "provider runtime error"
    ; summary = lazy "400 invalid_request"
    ; diagnostic = None
    }
  in
  check
    "attention stays blocked although the Keeper wakes on its own"
    (match
       Blocker.attention_of_blocker
         ~disposition:(Some (after Agent_core.Retry.Unknown_invalid_request))
         ~wakes_on_its_own:true
         (Some blocker)
     with
     | Blocker.Attention_blocked _ -> true
     | Blocker.Attention_clear | Blocker.Attention_retrying -> false);
  List.iter
    (fun (label, reason) ->
       check label (after reason = (R.Disp_retry_later, R.Reason_provider_runtime_error)))
    [ "a request the provider could not parse", Agent_core.Retry.Json_parse_error
    ; "a refusal whose body did not arrive", Agent_core.Retry.Refusal_body_not_received
    ]
;;

let read_pair ?(extras = []) kind reason =
  R.receipt_operator_disposition
    (`Assoc
        ([ "operator_disposition", `String kind; "operator_disposition_reason", `String reason ]
         @ extras))
;;

(* The reader takes a pair the classifier can write and refuses every other
   combination of the two labels. *)
let test_only_attainable_pairs_read_back () =
  let { attainable; _ } = Lazy.force walk in
  List.iter
    (fun kind ->
       List.iter
         (fun reason ->
            let pair = kind, reason in
            check
              (pair_to_string pair)
              (read_pair
                 (R.operator_disposition_kind_to_string kind)
                 (R.operator_disposition_reason_to_string reason)
               = if Hashtbl.mem attainable pair then Some pair else None))
         R.all_of_operator_disposition_reason)
    R.all_of_operator_disposition_kind
;;

let test_a_repeated_label_reads_as_nothing () =
  List.iter
    (fun (field, value) ->
       check
         (Printf.sprintf "%s given twice, once as %s" field value)
         (read_pair ~extras:[ field, `String value ] "pass" "healthy" = None))
    [ "operator_disposition", "pass"
    ; "operator_disposition", "effect_review_required"
    ; "operator_disposition_reason", "healthy"
    ; "operator_disposition_reason", "terminal_effect_failed"
    ]
;;

let suites =
  let case name run = Alcotest.test_case name `Quick run in
  [ ( "what the operator is told"
    , [ case "every end gets the expected pair" test_every_end_gets_the_expected_pair
      ; case "an unknown disposition is counted" test_unknown_is_counted_as_unmapped
      ; case "fields it does not read" test_fields_the_disposition_does_not_read
      ; case
          "a refusal and the lane walk agree"
          test_a_refusal_names_a_next_runtime_only_when_the_lane_walks_on
      ; case "which ends page the operator" test_which_ends_page_the_operator
      ; case "a rejected request blocks the Keeper" test_a_rejected_request_blocks_the_keeper
      ] )
  ; ( "reading the pair back"
    , [ case "only attainable pairs" test_only_attainable_pairs_read_back
      ; case "a repeated label" test_a_repeated_label_reads_as_nothing
      ] )
  ]
;;
