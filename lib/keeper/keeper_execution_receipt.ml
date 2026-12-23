(* Types, classification, and JSON helpers extracted to
   [Keeper_execution_receipt_types] (godfile decomp). *)
include Keeper_execution_receipt_types


let receipt_duration_ms receipt =
  match
    ( Masc_domain.parse_iso8601_opt receipt.started_at
    , Masc_domain.parse_iso8601_opt receipt.ended_at )
  with
  | Some started_at, Some ended_at -> max 0.0 ((ended_at -. started_at) *. 1000.0)
  | _ -> 0.0
;;

(* Cycle 51 observability: alert when [operator_disposition] cannot
   classify a receipt and falls through to the catch-all
   [(Disp_unknown, Reason_unmapped_runtime_state)].

   This counter alerts operators if a future refactor leaves a receipt
   tuple outside the typed classification below. *)
let () =
  Otel_metric_store.register_counter
    ~name:Keeper_metrics.(to_string ReceiptUnmappedDisposition)
    ~help:
      "Total receipts whose (outcome, runtime_outcome) tuple did not match any branch of \
       operator_disposition and fell through to the typed catch-all \
       (Disp_unknown, Reason_unmapped_runtime_state).  PR #11651 fixed the historical \
       'blocked' -> 'unknown' silent path; this counter alerts operators if a future \
       refactor reintroduces such a path. A non-zero rate is a regression signal — \
       investigate which receipt.outcome / runtime_outcome / terminal_reason_code \
       combination is unclassified.  Labels are intentionally omitted: receipt fields \
       are high-cardinality free-form strings; structured detail goes to the WARN log \
       line at the firing site."
    ()
;;

type operator_disposition_kind =
  | Disp_pass
  | Disp_fail_open_next_runtime
  | Disp_retry_later
  | Disp_pass_next_model
  | Disp_operator_action_required
  | Disp_effect_review_required
  | Disp_user_cancelled
  | Disp_skipped
  | Disp_unknown
[@@deriving enumerate]

let operator_disposition_kind_to_string = function
  | Disp_pass -> "pass"
  | Disp_fail_open_next_runtime -> "fail_open_next_runtime"
  | Disp_retry_later -> "retry_later"
  | Disp_pass_next_model -> "pass_next_model"
  | Disp_operator_action_required -> "operator_action_required"
  | Disp_effect_review_required -> Keeper_turn_disposition.effect_review_kind
  | Disp_user_cancelled -> "user_cancelled"
  | Disp_skipped -> "skipped"
  | Disp_unknown -> "unknown"
;;

let operator_disposition_kind_of_string s = List.find_opt (fun v -> String.equal (operator_disposition_kind_to_string v) s) all_of_operator_disposition_kind
;;

type operator_disposition_reason =
  | Reason_healthy
  | Reason_runtime_exhausted
  | Reason_config_invalid
  | Reason_authorization_refused
  | Reason_degraded_retry
  | Reason_runtime_fallback
  | Reason_transient_runtime_retry
  | Reason_provider_runtime_error
  | Reason_internal_error
  | Reason_input_required
  | Reason_cancelled
  | Reason_phase_skipped
  | Reason_transcript_corruption
  | Reason_official_client_session_refused
  | Reason_provider_attempt_effect_fenced
  | Reason_tool_correction_lost
  | Reason_accept_rejected
  | Reason_terminal_effect_failed
  | Reason_unmapped_runtime_state
[@@deriving enumerate]

let operator_disposition_reason_to_string = function
  | Reason_healthy -> "healthy"
  | Reason_runtime_exhausted -> "runtime_exhausted"
  | Reason_config_invalid -> "config_invalid"
  | Reason_authorization_refused -> "authorization_refused"
  | Reason_degraded_retry -> "degraded_retry"
  | Reason_runtime_fallback -> "runtime_fallback"
  | Reason_transient_runtime_retry -> "transient_runtime_retry"
  | Reason_provider_runtime_error -> "provider_runtime_error"
  | Reason_internal_error -> "internal_error"
  | Reason_input_required -> "input_required"
  | Reason_cancelled -> "cancelled"
  | Reason_phase_skipped -> "phase_skipped"
  | Reason_transcript_corruption -> "transcript_corruption"
  | Reason_official_client_session_refused -> "official_client_session_refused"
  | Reason_provider_attempt_effect_fenced ->
    Keeper_terminal_reason.effect_review_reason_to_wire Provider_attempt_effect_fenced
  | Reason_tool_correction_lost ->
    Keeper_terminal_reason.effect_review_reason_to_wire Tool_correction_lost
  | Reason_accept_rejected -> Keeper_internal_error.accept_rejected_kind
  | Reason_terminal_effect_failed ->
    Keeper_terminal_reason.effect_review_reason_to_wire Terminal_effect_failed
  | Reason_unmapped_runtime_state -> "unmapped_runtime_state"
;;

let operator_disposition_reason_of_string value =
  List.find_opt
    (fun reason -> String.equal (operator_disposition_reason_to_string reason) value)
    all_of_operator_disposition_reason
;;

(* Both directions use the same finite correspondence. A reader can
   recover the operator decision without interpreting a tool ID or prose. *)
type effect_review_reason = Keeper_terminal_reason.effect_review_reason =
  | Provider_attempt_effect_fenced
  | Tool_correction_lost
  | Terminal_effect_failed
[@@deriving enumerate]

let effect_reason = function
  | Provider_attempt_effect_fenced -> Reason_provider_attempt_effect_fenced
  | Tool_correction_lost -> Reason_tool_correction_lost
  | Terminal_effect_failed -> Reason_terminal_effect_failed
;;

type intervention =
  | Review_effect of effect_review_reason
  | Repair_configuration
[@@deriving enumerate]

let intervention_disposition = function
  | Review_effect reason -> Disp_effect_review_required, effect_reason reason
  | Repair_configuration -> Disp_operator_action_required, Reason_config_invalid
;;

let effect_review_of_disposition (kind, reason) =
  if kind = Disp_effect_review_required
  then List.find_opt (fun cause -> effect_reason cause = reason) all_of_effect_review_reason
  else None
;;

(* Each constructor describes one attainable outcome. The write-side
   classifier and the read-side inverse share this projection. In
   particular, recognizing both fields separately is insufficient. *)
module Decision = struct
  type verdict =
    | Degraded_retry
    | Internal_retry_on_next_runtime
    | Session_refused_on_candidate
    | Runtime_exhausted
    | Authorization_refused
    | Session_needs_attention
    | Request_rejected
    | Transcript_corruption
    | Runtime_fallback
    | Healthy
    | Input_required
    | Accept_rejected
    | Internal_retry
    | Session_held
    | Provider_retry
    | Transient_retry
    | Phase_skipped
    | Unmapped
    | Cancelled
    | Intervention of intervention
  [@@deriving enumerate]

  let pair = function
    | Degraded_retry -> Disp_fail_open_next_runtime, Reason_degraded_retry
    | Internal_retry_on_next_runtime -> Disp_fail_open_next_runtime, Reason_internal_error
    | Session_refused_on_candidate -> Disp_fail_open_next_runtime, Reason_official_client_session_refused
    | Runtime_exhausted -> Disp_fail_open_next_runtime, Reason_runtime_exhausted
    | Authorization_refused -> Disp_operator_action_required, Reason_authorization_refused
    | Session_needs_attention -> Disp_operator_action_required, Reason_official_client_session_refused
    | Request_rejected -> Disp_operator_action_required, Reason_provider_runtime_error
    | Transcript_corruption -> Disp_operator_action_required, Reason_transcript_corruption
    | Runtime_fallback -> Disp_pass_next_model, Reason_runtime_fallback
    | Healthy -> Disp_pass, Reason_healthy
    | Input_required -> Disp_pass, Reason_input_required
    | Accept_rejected -> Disp_retry_later, Reason_accept_rejected
    | Internal_retry -> Disp_retry_later, Reason_internal_error
    | Session_held -> Disp_retry_later, Reason_official_client_session_refused
    | Provider_retry -> Disp_retry_later, Reason_provider_runtime_error
    | Transient_retry -> Disp_retry_later, Reason_transient_runtime_retry
    | Phase_skipped -> Disp_skipped, Reason_phase_skipped
    | Unmapped -> Disp_unknown, Reason_unmapped_runtime_state
    | Cancelled -> Disp_user_cancelled, Reason_cancelled
    | Intervention action -> intervention_disposition action
  ;;

  let wire =
    List.map (fun verdict ->
      let ((kind, reason) as value) = pair verdict in
      operator_disposition_kind_to_string kind,
      operator_disposition_reason_to_string reason,
      value) all_of_verdict
  ;;

  let read ~kind ~reason =
    List.find_map (fun (k, r, pair) ->
      if String.equal kind k && String.equal reason r then Some pair else None) wire
  ;;
end

let receipt_operator_disposition receipt_json =
  let field name = Keeper_row_facts.unique_member name receipt_json in
  match field "operator_disposition", field "operator_disposition_reason" with
  | Some (`String kind), Some (`String reason) -> Decision.read ~kind ~reason
  | _ -> None
;;

(* A client admission failure alone says nothing about the rest of the
   assignment. A different candidate can be waiting without a call, or
   already probed, even when this input cannot be deferred. The walk
   records both independently of retries. Require the terminal and its
   actual pre-dispatch failure to agree. The receipt's runtime_id can name
   the original assignment instead of the failed candidate. *)
let client_refused_with_held_alternative err (receipt : t) =
  let module Refusal = Keeper_account_refusal in
  let open Keeper_runtime_walk_evidence in
  match Refusal.of_core_error err, receipt.runtime_lane_evidence with
  | None, _ | Some _, None | Some _, Some { terminal = Terminal_not_observed; _ } -> false
  | Some refusal, Some { failures; terminal = Candidate_terminal
      { runtime_id; attempt; failure; held; checked_waits } } ->
    let cause = Keeper_request_failure.Account_refused refusal in
    let other (wait : held) = not (String.equal wait.runtime_id runtime_id) in
    Refusal.candidate_local refusal
    && failure.cause = cause
    && (List.exists other held || List.exists other checked_waits)
    && List.exists
         (fun (observed : failure) ->
            observed.attempt = attempt
            && String.equal observed.runtime_id runtime_id
            && observed.dispatch = Rejected_before_dispatch
            && observed.failure.cause = cause)
         failures
;;

let decide (receipt : t) : Decision.verdict =
  let open Decision in
  (* Either half puts this turn on a degraded-retry lane: it dispatched on a
     lane an earlier turn deferred to, or it deferred one itself. The
     disposition is the same for both; only the receipt's label distinguishes
     which happened. *)
  let degraded_retry_on_the_receipt =
    Option.is_some receipt.degraded_retry_applied
    || Option.is_some receipt.degraded_retry_deferred
  in
  let fallback_on_the_receipt =
    receipt.runtime_fallback_applied
    || receipt.runtime_outcome = Runtime_passed_to_next_model
  in
  (* The path for a reason with no disposition of its own: what the system did
     about the turn (degraded retry, fallback) and the turn's outcome decide. *)
  let by_outcome ~accept_rejected =
    if degraded_retry_on_the_receipt
    then Degraded_retry
    else if fallback_on_the_receipt
    then Runtime_fallback
    (* "healthy" requires an explicit success signal: turn completed without
       error AND runtime reached the configured terminal. Any other fallthrough
       is an unmapped state — surface it as "unknown" so a new runtime_outcome
       or terminal reason does not silently display as "healthy" on the
       dashboard. See #9900 and CLAUDE.md anti-pattern #2.

       Cancelled is split out from the binary outcome so dashboards and replay
       decoders can distinguish a user-initiated cancellation from a true
       failure. Skipped corresponds to [Turn_fsm.PhaseGateSkip]
       ([Act_phase_gate_skip] in [proofs/turn_fsm/TurnFsmLaws.v]): a turn
       that intentionally never dispatched, so runtime never engaged. It is a
       successful no-op rather than a failure or an unmapped state, refining
       Rocq's [Ro_done] receipt outcome on the OCaml side. *)
    else (
      match receipt.outcome with
      | `Cancelled -> Cancelled
      | `Skipped -> Phase_skipped
      | `Ok when receipt.runtime_outcome = Runtime_completed -> Healthy
      | `Ok when receipt.runtime_outcome = Runtime_not_dispatched ->
        (* Pre-dispatch shortcut: the turn completed successfully without
           dispatching to the LLM (cached response, immediate tool result,
           or pre-dispatch check resolved the turn).  Treated as healthy
           because the outcome is success — the runtime was simply not
           needed. *)
        Healthy
      (* The official-client host-stop path writes a one-attempt runtime
         observation (masc#31312), so a successful turn does not arrive as
         [Runtime_not_observed]. A receipt that does is a producer hole and
         belongs in unmapped, per the contract above. *)
      | _ when accept_rejected ->
        (* Last, not first: the degraded-retry and fallback labels above say
           what the system DID about the rejection, which is the more useful
           fact when one of them applies — and today they claim 41 of the 42
           accept rejections on record. This arm names the remaining case
           instead of calling it an unclassified state. Not pageable: the
           provider was healthy, MASC's own accept contract refused the
           answer, and the keeper takes its next turn. Neither label above
           applied, so nothing is lined up on another runtime and the kind
           names none. *)
        Accept_rejected
      | _ ->
        Otel_metric_store.inc_counter Keeper_metrics.(to_string ReceiptUnmappedDisposition) ();
        Otel_metric_store.inc_counter
          Keeper_metrics.(to_string ExecutionReceiptFailures)
          ~labels:[ "keeper", receipt.keeper_name; "site", Keeper_execution_receipt_failure_site.(to_label Unmapped_disposition) ]
          ();
        Log.Keeper.warn
          ~keeper_name:receipt.keeper_name
          "operator_disposition: unmapped (outcome=%s runtime_outcome=%s \
           terminal_reason=%s completion_contract_result=%s error_kind=%s) — investigate \
           regression of #11651 silent-path fix"
          (outcome_kind_to_string receipt.outcome)
          (runtime_outcome_to_string receipt.runtime_outcome)
          (Keeper_terminal_reason.to_wire receipt.terminal_reason)
          (completion_contract_result_to_string receipt.completion_contract_result)
          (Option.value
             (Option.map error_kind_to_string receipt.error_kind)
             ~default:"<none>");
        Unmapped)
  in
  match receipt.terminal_reason with
  | Keeper_terminal_reason.Input_required -> Input_required
  | Keeper_terminal_reason.Completed
  | Keeper_terminal_reason.Checkpoint
  | Keeper_terminal_reason.Supervisor_stop
  | Keeper_terminal_reason.External_cancel
  | Keeper_terminal_reason.Phase_not_executable _
  | Keeper_terminal_reason.Registry_phase_missing -> by_outcome ~accept_rejected:false
  | Keeper_terminal_reason.Failed err ->
    (match Keeper_terminal_reason.failure_class err with
     | Keeper_terminal_reason.Transcript_corruption ->
       (* Admission refused the stored history before provider dispatch, so
          nothing left the process. What reaches this arm is a break no
          synthesized tool result repairs: the Keeper cannot save a checkpoint
          and fails every later turn at the same message, and boot recovery
          leaves that latch standing. An operator repairs the history with a
          checkpoint purge. *)
       Transcript_corruption
     | Keeper_terminal_reason.Official_client_session_refused refusal ->
       (* Refused before provider dispatch because of the vendor session's
          state, so no toml edit changes it (#38402). What follows depends on
          which session fact refused. *)
       (match refusal with
        | Keeper_official_client_session_refusal.Gate_continuation_unresumable
        | Keeper_official_client_session_refusal.Gate_context_frontier_missing
        | Keeper_official_client_session_refusal.Gate_canonical_context_changed
        | Keeper_official_client_session_refusal.Task_reference_unbound ->
          (* The continuation or reference is bound to one vendor session that
             no longer matches. Every later turn meets the same session, so a
             person decides what happens to the bound work. *)
          Session_needs_attention
        | Keeper_official_client_session_refusal.Claim_held_by_this_process ->
          (* Another turn of this process holds the claim; a later cycle finds
             it released. *)
          Session_held
        | Keeper_official_client_session_refusal.Task_reference_unsupported
        | Keeper_official_client_session_refusal.Continuation_on_other_runtime
        | Keeper_official_client_session_refusal.Guest_sessions_in_server_home ->
          (* A fact of this candidate alone (its client cannot carry the
             reference, it is not the continuation's runtime, or it saves a
             guest's session in the server's home): the lane walks
             on to the next candidate, and this receipt is reached only when the
             walk had none left to call (none left, or every one left inside a
             wait its provider stated). *)
          Session_refused_on_candidate)
     | Keeper_terminal_reason.Effect_review_required reason ->
       (* An earlier retry cannot settle a later tool effect. Keep the
          receipt actionable even as the Keeper moves on to another turn. *)
       Intervention (Review_effect reason)
     | Keeper_terminal_reason.Runtime_exhausted ->
       Runtime_exhausted
     | Keeper_terminal_reason.Config_invalid ->
       if client_refused_with_held_alternative err receipt
       then (
         if degraded_retry_on_the_receipt
         then Degraded_retry
         else Provider_retry)
       else Intervention Repair_configuration
     | Keeper_terminal_reason.Authorization_refused ->
       (* The error says the provider refused under authorization and nothing
          more. In September every one of these 852 turns was a usage limit
          (838 weekly, 14 five-hour), which holds that runtime for days, so
          [Disp_retry_later] would put the keeper against the same wall on every
          later cycle. The operator moves the slot instead, and the audit log
          records that they do: all 316 [runtime_config_write] entries came from
          operator surfaces, none from a keeper. Short-period limits arrive as
          [api_error_rate_limited] and never reach this arm. *)
       Authorization_refused
     | Keeper_terminal_reason.Provider_runtime_failure retry ->
       if degraded_retry_on_the_receipt
       then Degraded_retry
       else if fallback_on_the_receipt
       then Runtime_fallback
       else (
         (* Neither a degraded-retry lane nor a fallback is on this terminal
            receipt, so nothing is lined up on another runtime and the kind
            names none. The Keeper remains live and its keepalive cadence may
            run another turn later. The walk inside the turn may still have
            routed to more than one candidate: [runtime_lane_attempt_count]
            carries that, and the kind does not read it. *)
         match retry with
         | Keeper_terminal_reason.Transient ->
           Transient_retry
         | Keeper_terminal_reason.Persistent ->
           Provider_retry
         | Keeper_terminal_reason.Request_rejected ->
           Request_rejected)
     | Keeper_terminal_reason.Internal_error ->
       (* A degraded-retry lane on the receipt gets the kind [by_outcome] and
          the provider arm above give it; the reason stays
          [Reason_internal_error], so the lane does not relabel the cause.
          With no such lane the turn left nothing for a later one:
          [Keeper_runtime_failure_route] answers every internal error with
          [Exhausted_visible_alive], so the Keeper stays live and a later
          keepalive cycle may run its lane again. A fallback is not read
          here: a failed turn never carries one
          ([Keeper_agent_run_receipt.lane_attempt_facts]). *)
       if degraded_retry_on_the_receipt
       then Internal_retry_on_next_runtime
       else Internal_retry
     | Keeper_terminal_reason.Accept_rejected -> by_outcome ~accept_rejected:true
     | Keeper_terminal_reason.No_failure_policy -> by_outcome ~accept_rejected:false)
;;

let operator_disposition receipt = Decision.pair (decide receipt)
;;

let to_json_with_operator_disposition
      (receipt : t)
      ~disposition
      ~disposition_reason
  =
  let terminal_reason_code = Keeper_terminal_reason.to_wire receipt.terminal_reason in
  let operator_disposition = operator_disposition_kind_to_string disposition in
  let operator_disposition_reason =
    operator_disposition_reason_to_string disposition_reason
  in
  let error_json =
    match receipt.error_kind, receipt.error_message with
    | None, None -> `Null
    | error_kind, error_message ->
      `Assoc
        [ ( "kind"
          , string_opt_json (Option.map error_kind_to_string error_kind) )
        ; ( "message", string_opt_json error_message )
        ]
  in
  let runtime_contract =
    Keeper_runtime_contract.runtime_observability_contract_json_from_fields
      ~keeper_name:receipt.keeper_name
      ~trace_id:receipt.trace_id
      ~session_id:receipt.trace_id
      ?keeper_turn_id:receipt.turn_count
      ?task_id:receipt.current_task_id
      ~sandbox_profile:(Keeper_types_profile_sandbox.sandbox_profile_to_string receipt.sandbox_kind)
      ?sandbox_root:receipt.sandbox_root
      ~network_mode:receipt.network_mode
      ~runtime_profile:(receipt.runtime_id)
      ()
  in
  let action_radius =
    Keeper_runtime_contract.action_radius_json
      ~tool_name:"keeper_turn"
      ~input:
        (`Assoc
            [ "action", `String "run_turn"
            ; "target_kind", `String "keeper"
            ; "target_path", string_opt_json receipt.sandbox_root
            ])
      ~duration_ms:(receipt_duration_ms receipt)
      ?error:receipt.error_message
      ~sandbox_target:(Keeper_types_profile_sandbox.sandbox_profile_to_string receipt.sandbox_kind)
      ~path_params:[ "target_path" ]
      ()
  in
  `Assoc
    [ "schema", `String Keeper_types_support.execution_receipt_schema
    ; "recorded_at", `String receipt.ended_at
    ; "keeper_name", `String receipt.keeper_name
    ; "trace_id", `String receipt.trace_id
    ; ( "turn_count", Json_util.int_opt_to_json receipt.turn_count )
    ; ( "agent_core_turn_count", Json_util.int_opt_to_json receipt.agent_core_turn_count )
    ; ( "current_task_id", string_opt_json receipt.current_task_id )
    ; "outcome", `String (outcome_kind_to_receipt_tag receipt.outcome)
    ; "terminal_reason_code", `String terminal_reason_code
    ; "operator_disposition", `String operator_disposition
    ; "operator_disposition_reason", `String operator_disposition_reason
    ; "runtime_contract", runtime_contract
    ; "action_radius", action_radius
    ; "response_text_present", `Bool receipt.response_text_present
    ; ( "completion_contract_result"
      , `String (completion_contract_result_to_string receipt.completion_contract_result) )
    ; ( "actionable_signal"
      , match receipt.actionable_signal with
        | Some signal -> `String (Keeper_contract_classifier.actionable_signal_label signal)
        | None -> `Null )
    ; ( "tool_surface"
      , `Assoc
          [ ( "turn_lane"
            , Keeper_agent_tool_surface.turn_lane_to_yojson receipt.tool_surface.turn_lane
            )
          ] )
    ; ( "sandbox"
      , `Assoc
          [ "kind", `String (Keeper_types_profile_sandbox.sandbox_profile_to_string receipt.sandbox_kind)
          ; ( "sandbox_root", string_opt_json receipt.sandbox_root )
          ; ( "network_mode"
            , `String (Keeper_types_profile_sandbox.network_mode_to_string receipt.network_mode) )
          ] )
    ; ( "runtime"
      , `Assoc
          [ "name", `String (receipt.runtime_id)
          ; "selected_model", string_opt_json receipt.runtime_selected_model
          ; "attempt_count", `Int receipt.runtime_attempt_count
          ; "lane_attempt_count", `Int receipt.runtime_lane_attempt_count
          ; "lane_evidence", (match receipt.runtime_lane_evidence with
              | Some evidence -> Keeper_runtime_walk_evidence.to_yojson evidence
              | None -> `Null)
          ; "fallback_applied", `Bool receipt.runtime_fallback_applied
          ; "outcome", `String (runtime_outcome_to_string receipt.runtime_outcome)
          ; "agent_core_internal_runtime_allowed", `Bool receipt.agent_core_internal_runtime_allowed
          ; "degraded_retry_applied", degraded_retry_json receipt.degraded_retry_applied
          ; "degraded_retry_deferred", degraded_retry_json receipt.degraded_retry_deferred
          ] )
    ; ( "stop_reason"
      , match receipt.stop_reason with
        | Some value -> `String (stop_reason_to_string value)
        | None -> `Null )
    ; "error", error_json
    ; "started_at", `String receipt.started_at
    ; "ended_at", `String receipt.ended_at
    ; ( "extra_system_context_digest"
      , string_opt_json receipt.extra_system_context_digest )
    ; ( "extra_system_context_injected_size"
      , Json_util.int_opt_to_json receipt.extra_system_context_injected_size )
    ; ( "extra_system_context_computed_size"
      , Json_util.int_opt_to_json receipt.extra_system_context_computed_size )
    ]
;;

let to_json receipt =
  let disposition, disposition_reason = operator_disposition receipt in
  to_json_with_operator_disposition receipt ~disposition ~disposition_reason
;;

(* Receipt-local operator notification. [append] emits only from durable
   receipt evidence; it makes no watchdog or liveness claim for a keeper that
   did not produce a receipt. *)
let needs_operator_broadcast = function
  | Disp_operator_action_required
  | Disp_effect_review_required
  | Disp_unknown -> true
  | Disp_pass
  | Disp_fail_open_next_runtime
  | Disp_retry_later
  | Disp_pass_next_model
  | Disp_user_cancelled
  | Disp_skipped -> false
;;

let operator_broadcast_payload (receipt : t) ~disposition ~reason =
  let terminal_reason_code = Keeper_terminal_reason.to_wire receipt.terminal_reason in
  let disposition_s = operator_disposition_kind_to_string disposition in
  let reason_s = operator_disposition_reason_to_string reason in
  `Assoc
    [ "schema", `String "keeper.operator_broadcast_required.v1"
    ; "keeper_name", `String receipt.keeper_name
    ; "trace_id", `String receipt.trace_id
    ; ( "turn_count", Json_util.int_opt_to_json receipt.turn_count )
    ; "disposition", `String disposition_s
    ; "disposition_reason", `String reason_s
    ; "outcome", `String (outcome_kind_to_receipt_tag receipt.outcome)
    ; "terminal_reason_code", `String terminal_reason_code
    ; ( "current_task_id", string_opt_json receipt.current_task_id )
    ; "response_text_present", `Bool receipt.response_text_present
    ; "runtime_id", `String (receipt.runtime_id)
    ; "runtime_outcome", `String (runtime_outcome_to_string receipt.runtime_outcome)
    ; ( "completion_contract_result"
      , `String (completion_contract_result_to_string receipt.completion_contract_result) )
    ; ( "actionable_signal"
      , match receipt.actionable_signal with
        | Some signal -> `String (Keeper_contract_classifier.actionable_signal_label signal)
        | None -> `Null )
    ; ( "sandbox"
      , `Assoc
          [ "kind", `String (Keeper_types_profile_sandbox.sandbox_profile_to_string receipt.sandbox_kind)
          ; "sandbox_root", string_opt_json receipt.sandbox_root
          ; ( "network_mode"
            , `String (Keeper_types_profile_sandbox.network_mode_to_string receipt.network_mode) )
          ] )
    ; ( "stop_reason"
      , match receipt.stop_reason with
        | Some value -> `String (stop_reason_to_string value)
        | None -> `Null )
    ; ( "error_kind"
      , match receipt.error_kind with
        | Some v -> `String (error_kind_to_string v)
        | None -> `Null )
    ; ( "error_message", string_opt_json receipt.error_message )
    ; "ended_at", `String receipt.ended_at
    ]
;;

let emit_operator_broadcast_event config (receipt : t) ~disposition ~reason =
  let payload = operator_broadcast_payload receipt ~disposition ~reason in
  let event =
    Activity_graph.emit
      config
      ~actor:{ Activity_graph.kind = "agent"; id = receipt.keeper_name }
      ~kind:"keeper.operator_broadcast_required"
      ~payload
      ()
  in
  Log.Keeper.warn
    ~keeper_name:receipt.keeper_name
    "%s: operator_broadcast_required emitted disposition=%s reason=%s seq=%d"
    receipt.keeper_name
    (operator_disposition_kind_to_string disposition)
    (operator_disposition_reason_to_string reason)
    event.seq
;;

let emit_operator_broadcast config (receipt : t) ~disposition ~reason =
  emit_operator_broadcast_event config receipt ~disposition ~reason
;;

let append_notifying_commit ?ts (config : Workspace.config) (receipt : t) ~on_committed =
  let store =
    Keeper_types_support.keeper_execution_receipt_store config receipt.keeper_name
  in
  let disposition, reason = operator_disposition receipt in
  let receipt_json =
    to_json_with_operator_disposition
      receipt
      ~disposition
      ~disposition_reason:reason
  in
  (* NDT-OK: capture a single write time for both the UTC partition
     and its link, even if the guard pauses across midnight. *)
  let ts = match ts with Some t -> t | None -> Unix.gettimeofday () in
  let location = Keeper_types_support.keeper_store_location config
      receipt.keeper_name Dated_jsonl.Store.Keeper.Execution_receipts in
  let path = (Dated_jsonl.Store.dated_path location ~ts).path in
  let committed = ref false in
  let protect_post_commit where f =
    match f () with
    | () -> ()
    | exception (Eio.Cancel.Cancelled _ as e) -> raise e
    | exception exn when Keeper_owner_signals.is_owner_cancel_reason exn -> raise exn
    | exception exn when !committed ->
      Log.Keeper.warn ~keeper_name:receipt.keeper_name
        "receipt committed to %s before %s failed: %s" path where (Printexc.to_string exn)
  in
  protect_post_commit "append cleanup" (fun () ->
    Fun.protect ~finally:(fun () ->
      Dashboard_observation_commit.written ~base_path:config.base_path ~scope:`Workspace `Telemetry)
      (fun () ->
        Dated_jsonl.append_notifying_commit ~ts store receipt_json ~on_committed:(fun () ->
          on_committed path;
          committed := true)));
  (* The store lock is released before notifications or manifest I/O. *)
  protect_post_commit "roster notification" (fun () ->
    Keeper_row_broadcast.changed ~keeper_name:receipt.keeper_name);
  if needs_operator_broadcast disposition
  then (
    let disposition_label = operator_disposition_kind_to_string disposition in
    let reason_label = operator_disposition_reason_to_string reason in
    (try
       emit_operator_broadcast config receipt ~disposition ~reason
     with
      | Eio.Cancel.Cancelled _ as e -> raise e
      | e when Keeper_owner_signals.is_owner_cancel_reason e -> raise e
      | exn ->
        (* fail-closed: log loud, do not silently swallow. The append itself
           has already persisted the receipt; the broadcast failure is its
           own diagnostic that watchdogs/log alerts will pick up. *)
        Otel_metric_store.inc_counter
          Keeper_metrics.(to_string ExecutionReceiptFailures)
          ~labels:[ "keeper", receipt.keeper_name; "site", Keeper_execution_receipt_failure_site.(to_label Emit_failed) ]
          ();
        Log.Keeper.error
          ~keeper_name:receipt.keeper_name
          "%s: operator_broadcast_required EMIT FAILED disposition=%s reason=%s exn=%s"
          receipt.keeper_name
          disposition_label
          reason_label
          (Printexc.to_string exn)))
;;

let append config receipt = append_notifying_commit config receipt ~on_committed:ignore

(* The Keeper's newest receipt row that is JSON: the store's kept fact, which
   reads no file once it is held. Both readers below take it, so they answer
   from one row. *)
let newest_receipt_row (config : Workspace.config) keeper_name =
  let store = Keeper_types_support.keeper_execution_receipt_store config keeper_name in
  match Dated_jsonl.read_fact store Dated_jsonl.newest_parsed_row with
  | Fact_cell.Held row | Fact_cell.Read_and_kept row | Fact_cell.Read_not_kept row ->
    Ok row
  | Fact_cell.Read_failed err -> Error (store, err)
;;

let json_of_latest = function
  | Ok row -> row
  | Error (store, _) ->
    (* [latest_json] has always read stores the strict reader refuses
       leniently. Never use this fallback to diagnose a turn failure. *)
    (match Dated_jsonl.read_recent store 1 with
     | [ json ] -> Some json
     | _ -> None)
;;

let latest_json config keeper_name = json_of_latest (newest_receipt_row config keeper_name)

type receipt_turn =
  { receipt_trace_id : string
  ; receipt_turn_count : int option
  ; receipt_ended_at : string
  }

type runtime_lane_observation =
  | Runtime_lane_observed of
      { turn : receipt_turn; evidence : Keeper_runtime_walk_evidence.t }
  | Runtime_lane_not_observed of receipt_turn
  | Runtime_lane_unreadable of { turn : receipt_turn option; field : string }

let runtime_lane_observation_of_receipt_json json =
  let open Result.Syntax in
  let member path key json =
    Option.to_result ~none:path (Keeper_row_facts.unique_member key json)
  in
  let string path key json =
    let* value = member path key json in
    match value with
    | `String value -> Ok value
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> Error path
  in
  let identity =
    let* receipt_trace_id = string "trace_id" "trace_id" json in
    let* turn_count = member "turn_count" "turn_count" json in
    let* receipt_turn_count = match turn_count with
      | `Int value -> Ok (Some value)
      | `Null -> Ok None
      | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `String _ -> Error "turn_count" in
    let* receipt_ended_at = string "ended_at" "ended_at" json in
    Ok { receipt_trace_id; receipt_turn_count; receipt_ended_at }
  in
  match identity with
  | Error field -> Runtime_lane_unreadable { turn = None; field }
  | Ok turn ->
    let evidence =
      let* runtime = member "runtime" "runtime" json in
      let* evidence = member "runtime.lane_evidence" "lane_evidence" runtime in
      match evidence with
      | `Null -> Ok None
      | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _) as evidence ->
        Keeper_runtime_walk_evidence.of_yojson evidence
        |> Result.map Option.some
        |> Result.map_error (fun _ -> "runtime.lane_evidence")
    in
    (match evidence with
     | Ok (Some evidence) -> Runtime_lane_observed { turn; evidence }
     | Ok None -> Runtime_lane_not_observed turn
     | Error field -> Runtime_lane_unreadable { turn = Some turn; field })
;;

let runtime_lane_observation_to_yojson observation =
  let state, turn, evidence, error = match observation with
    | Runtime_lane_observed { turn; evidence } ->
      "observed", Some turn, Keeper_runtime_walk_evidence.to_observation_yojson evidence, `Null
    | Runtime_lane_not_observed turn -> "not_observed", Some turn, `Null, `Null
    | Runtime_lane_unreadable { turn; field } -> "unreadable", turn, `Null, `String field
  in
  let turn = match turn with
    | None -> `Null
    | Some turn ->
      `Assoc [ "trace_id", `String turn.receipt_trace_id
             ; "turn_count", Json_util.int_opt_to_json turn.receipt_turn_count
             ; "ended_at", `String turn.receipt_ended_at ]
  in
  `Assoc [ "state", `String state; "turn", turn; "evidence", evidence; "error", error ]
;;

let runtime_lane_observation_of_yojson json =
  let open Result.Syntax in
  let fields expected = function
    | `Assoc values when List.equal String.equal (List.sort String.compare expected)
        (List.sort String.compare (List.map fst values)) -> Ok values
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
      Error "runtime_lane_observation fields"
  in
  let string key values = match List.assoc key values with
    | `String value -> Ok value
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> Error key in
  let null key values = match List.assoc key values with
    | `Null -> Ok ()
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ -> Error key in
  let source_turn json =
    let* values=fields ["trace_id";"turn_count";"ended_at"] json in
    let* receipt_trace_id=string "trace_id" values in
    let* receipt_ended_at=string "ended_at" values in
    let* receipt_turn_count=match List.assoc "turn_count" values with
      | `Null -> Ok None
      | `Int value -> Ok (Some value)
      | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `String _ -> Error "turn_count" in
    Ok {receipt_trace_id;receipt_turn_count;receipt_ended_at}
  in
  (* Independently recover a unique valid source identity even if another
     field is corrupt. Never substitute the roster's current trace. *)
  let turn=match json with
    | `Assoc values ->
      (match List.filter (fun (key, _) -> String.equal key "turn") values with
       | [_, value] -> Result.to_option (source_turn value)
       | [] | _ :: _ -> None)
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None in
  let decode () =
    let* values=fields ["state";"turn";"evidence";"error"] json in
    let* state=string "state" values in
    match state with
    | "observed" ->
      let* ()=null "error" values in
      let* turn=source_turn (List.assoc "turn" values) in
      let* evidence=Keeper_runtime_walk_evidence.of_observation_yojson
        (List.assoc "evidence" values) in
      Ok (Runtime_lane_observed {turn;evidence})
    | "not_observed" ->
      let* ()=null "error" values in
      let* ()=null "evidence" values in
      let* turn=source_turn (List.assoc "turn" values) in
      Ok (Runtime_lane_not_observed turn)
    | "unreadable" ->
      let* ()=null "evidence" values in
      let* field=string "error" values in
      let* turn=match List.assoc "turn" values with
        | `Null -> Ok None
        | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _) as value ->
          Result.map Option.some (source_turn value) in
      Ok (Runtime_lane_unreadable {turn;field})
    | _ -> Error "runtime_lane_observation.state"
  in
  match json with
  | `Null -> None
  | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _) ->
    Some (match decode () with
      | Ok observation -> observation
      | Error field -> Runtime_lane_unreadable {turn;field})
;;

type latest_receipt_summary =
  { latest_outcome : outcome_kind
  ; latest_terminal_reason_code : string
  ; latest_error_message : string option
  ; latest_ended_at : string
  ; latest_runtime_lane : runtime_lane_observation
  }

type latest_receipt_reading =
  | No_receipt
  | Latest_receipt of latest_receipt_summary
  | Latest_receipt_undecodable of { field : string }
  | Receipt_store_unreadable of Dated_jsonl.read_error

type operator_disposition = operator_disposition_kind * operator_disposition_reason

type observed_row =
  { json : Yojson.Safe.t
  ; lane : runtime_lane_observation Lazy.t
  ; decision : operator_disposition option Lazy.t
  }

type latest_observation =
  { row : observed_row option
  ; diagnosis : (latest_receipt_reading Lazy.t, Dated_jsonl.read_error) result
  }

type reference_turn = Keeper_row_facts.reference_turn =
  | Other_trace
  | During of { number : int; started_at : float }
  | After of { number : int; ended_at : float }

type intervention_state =
  | Unreported
  | Active_report of intervention
  | Superseded_by_receipt
  | Decision_review

type operator_actions =
  { recorded : operator_disposition option
  ; effective : operator_disposition option
  ; reference : reference_turn option
  ; receipt_current : bool
  ; report : intervention_state
  }

let recorded_at row =
  match Keeper_row_facts.unique_member "recorded_at" row with
  | Some (`String at) -> Masc_domain.parse_iso8601_opt at
  | None | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) -> None
;;

let applies_to_turn ~trace_id ~reference observation =
  Result.is_ok observation.diagnosis
  && Option.exists (fun row ->
    Keeper_row_facts.belongs_to_turn ~trace_id ~reference ~number_key:"turn_count"
      ~observed_at:recorded_at row.json) observation.row
;;

(* The failure store owns successful recovery, including its durable
   reset. A rest, a checkpoint, or even an early success receipt is not
   that commit. Only a verified new intervention can replace a live one,
   and a setup refusal cannot settle an earlier tool effect. *)
let replaces_report intervention (kind, _reason) =
  match intervention with
  | Some (Review_effect _) -> kind = Disp_effect_review_required
  | None | Some Repair_configuration ->
    (* A runtime blocker can have no receipt-shaped intervention. *)
    kind = Disp_effect_review_required || kind = Disp_operator_action_required
;;

(* A matching clock can select a legacy record, but only the explicit
   pair written by this turn can displace a live report. *)
let on_reported_turn ~key (trace, number) json =
  Keeper_row_facts.trace_id json = Some (Keeper_id.Trace_id.to_string trace)
  && Keeper_row_facts.turn_number key json = Some number
;;

let operator_actions ?turn ?failure_precedes_turn ~trace_id ~intervention observation =
  let recorded = Option.bind observation.row (fun row -> Lazy.force row.decision) in
  let receipt_current = applies_to_turn ~trace_id ~reference:turn observation in
  let follows_report () =
    match failure_precedes_turn, observation.row with
    | Some (trace, number), Some row
      when receipt_current && Option.exists (replaces_report intervention) recorded ->
      on_reported_turn ~key:"turn_count" (trace, number) row.json
    | Some _, Some _ | None, _ | Some _, None -> false
  in
  let report, effective =
    match intervention with
    | (Some _ | None) when follows_report () -> Superseded_by_receipt, recorded
    | Some action -> Active_report action, Some (intervention_disposition action)
    | None -> Unreported, (if receipt_current then recorded else None)
  in
  { recorded; effective; reference = turn; receipt_current; report }
;;

type failure_standing =
  | No_live_failure
  | Current_failure
  | Inherited_by of (Keeper_id.Trace_id.t * int)

let select_turn_actions actions ~failure ~receipt_selected ~decision_review =
  let receipt_current = actions.receipt_current && receipt_selected in
  let follows_failure json =
    match failure with
    | No_live_failure -> true
    | Current_failure -> false
    | Inherited_by turn -> on_reported_turn ~key:"turn_id" turn json
  in
  let report, effective =
    match decision_review with
    | Some (row, reason) when follows_failure row ->
      Decision_review, Some (intervention_disposition (Review_effect reason))
    | Some _ | None ->
      (match actions.report with
       | Active_report _ -> actions.report, actions.effective
       | Unreported | Superseded_by_receipt | Decision_review ->
         if receipt_current && Option.is_none decision_review then actions.report, actions.effective
         else Unreported, None)
  in
  { actions with receipt_current; report; effective }
;;

let diagnosis observation =
  match observation.diagnosis with
  | Ok reading -> Lazy.force reading
  | Error error -> Receipt_store_unreadable error
;;

let diagnosis_for_trace ?turn ~trace_id observation =
  match diagnosis observation with
  | (Receipt_store_unreadable _ | No_receipt) as result -> result
  | (Latest_receipt _ | Latest_receipt_undecodable _) as result ->
    if applies_to_turn ~trace_id ~reference:turn observation then result else No_receipt
;;

let observe_row json =
  { json
  ; lane = lazy (runtime_lane_observation_of_receipt_json json)
  ; decision = lazy (receipt_operator_disposition json)
  }
;;

let latest_receipt_reading_of_row { json; lane } =
  match
    Option.bind
      (Keeper_row_facts.unique_string "outcome" json)
      Keeper_execution_receipt_outcome_kind.outcome_kind_of_receipt_tag
  with
  | None -> Latest_receipt_undecodable { field = "outcome" }
  | Some latest_outcome ->
    (match
       ( Keeper_row_facts.unique_string "terminal_reason_code" json
       , Keeper_row_facts.unique_string "ended_at" json )
     with
     | None, _ -> Latest_receipt_undecodable { field = "terminal_reason_code" }
     | _, None -> Latest_receipt_undecodable { field = "ended_at" }
     | Some latest_terminal_reason_code, Some latest_ended_at ->
       Latest_receipt
         { latest_outcome
         ; latest_terminal_reason_code
         ; latest_error_message =
             Option.bind
               (Json_util.assoc_member_opt "error" json)
               (Json_util.assoc_string_opt "message")
         ; latest_ended_at
         ; latest_runtime_lane = Lazy.force lane
         })
;;

let strict_reading = function
  | Error (_, err) -> Receipt_store_unreadable err
  | Ok None -> No_receipt
  | Ok (Some row) -> latest_receipt_reading_of_row row
;;

let read_latest_receipt config keeper_name =
  newest_receipt_row config keeper_name
  |> Result.map (Option.map observe_row)
  |> strict_reading
;;

let observe_latest config keeper_name =
  let source = newest_receipt_row config keeper_name in
  let row = Option.map observe_row (json_of_latest source) in
  let diagnosis =
    match source with
    | Ok _ -> Ok (lazy (strict_reading (Ok row)))
    | Error (_, error) -> Error error
  in
  { row; diagnosis }
;;

let latest_json_by_keeper (config : Workspace.config) keeper_names =
  keeper_names
  |> List.filter_map (fun keeper_name ->
    match latest_json config keeper_name with
    | Some json -> Some (keeper_name, json)
    | None -> None)
;;
