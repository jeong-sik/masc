open Keeper_approval_queue_result
open Keeper_approval_queue_rules_types
module Exact_output = Agent_core.Exact_output
open Hitl_summary_flow_outcome
open Hitl_summary_flow_prepare
open Hitl_summary_exact_queue
open Hitl_summary_exact_settlement

let same_catalog_generation left right =
  String.equal
    (Exact_output.catalog_generation_fingerprint left)
    (Exact_output.catalog_generation_fingerprint right)
;;

let same_catalog_evidence left right =
  String.equal
    (Exact_output.catalog_evidence_sha256 left)
    (Exact_output.catalog_evidence_sha256 right)
;;

let same_target_identity left right =
  String.equal
    (Exact_output.target_identity_fingerprint left)
    (Exact_output.target_identity_fingerprint right)
;;

let receipt_matches
      (left : Exact_output.receipt)
      (right : Exact_output.receipt)
  =
  String.equal
    (left |> Exact_output.receipt_call_id |> Exact_output.call_id_to_string)
    (right |> Exact_output.receipt_call_id |> Exact_output.call_id_to_string)
  && String.equal
       (Exact_output.receipt_plan_fingerprint left)
       (Exact_output.receipt_plan_fingerprint right)
  && String.equal
       (Exact_output.receipt_request_body_sha256 left)
       (Exact_output.receipt_request_body_sha256 right)
  && same_catalog_generation
       (Exact_output.receipt_catalog_generation left)
       (Exact_output.receipt_catalog_generation right)
  && same_catalog_evidence
       (Exact_output.receipt_catalog_evidence left)
       (Exact_output.receipt_catalog_evidence right)
  && same_target_identity
       (Exact_output.receipt_target_identity left)
       (Exact_output.receipt_target_identity right)
;;

let success_provenance_matches (flow_success : Exact_output.flow_success) =
  let candidate = Exact_output.flow_success_candidate flow_success in
  let identity = candidate.visit.identity in
  let success = Exact_output.flow_success_output flow_success in
  let provenance = success.provenance in
  String.equal
    (Exact_output.call_id_to_string success.call_id)
    (candidate.receipt
     |> Exact_output.receipt_call_id
     |> Exact_output.call_id_to_string)
  && receipt_matches candidate.receipt success.receipt
  && same_catalog_generation
       identity.catalog_generation
       (Exact_output.receipt_catalog_generation candidate.receipt)
  && same_catalog_evidence
       identity.catalog_evidence
       (Exact_output.receipt_catalog_evidence candidate.receipt)
  && same_target_identity
       identity.target_identity
       (Exact_output.receipt_target_identity candidate.receipt)
  && same_catalog_generation
       identity.catalog_generation
       (Exact_output.plan_provenance_catalog_generation provenance)
  && same_catalog_evidence
       identity.catalog_evidence
       (Exact_output.plan_provenance_catalog_evidence provenance)
  && same_target_identity
       identity.target_identity
       (Exact_output.plan_provenance_target_identity provenance)
;;

type semantic_rejection =
  | Semantic_provenance_mismatch
  | Semantic_domain_invalid of string

let validate_success (prepared : prepared_flow) flow_success =
  if not (success_provenance_matches flow_success)
  then Exact_output.Reject_and_advance Semantic_provenance_mismatch
  else
    let call_id =
      flow_success
      |> Exact_output.flow_success_candidate
      |> fun candidate -> candidate.receipt
      |> Exact_output.receipt_call_id
      |> Exact_output.call_id_to_string
    in
    let success = Exact_output.flow_success_output flow_success in
    match
      Hitl_summary_request.parse_summary
        ~generated_at:prepared.generated_at
        ~model_run_id:call_id
        success.output
    with
    | Error detail ->
      Exact_output.Reject_and_advance (Semantic_domain_invalid detail)
    | Ok summary -> Exact_output.Accept summary
;;

let validate_cli_answer (prepared : prepared_flow) ~call_id json =
  Hitl_summary_request.parse_summary
    ~generated_at:prepared.generated_at
    ~model_run_id:call_id
    json
  |> Result.map_error (fun detail -> Semantic_domain_invalid detail)
;;

let commit_summary
      ~queue_ops
      (prepared : prepared_flow)
      ~on_summary
      ~(answered_by : Exact_lane_walk.kind)
      identity
      summary
  =
  let entry = prepared.entry in
  match complete_exact_attempt queue_ops entry identity summary with
  | Ok { write_outcome = Fsync_completed; _ } ->
    record_outcome
      (match answered_by with
       | Exact_lane_walk.Http -> Ok_summary
       | Exact_lane_walk.Cli -> Ok_summary_cli);
    on_summary summary
  | Ok { write_outcome = Visible_sync_unconfirmed detail; _ } ->
    record_outcome Terminal_sync_unconfirmed;
    signal_terminalization_persistence_failure
      entry
      "completion sync"
      detail
  | Error error when exact_attempt_source_resolved entry error ->
    record_outcome Source_resolved
  | Error (Exact_attempt_rejected rejection) ->
    raise (Exact_terminalization_rejected rejection)
  | Error (Exact_attempt_storage_error error) ->
    record_outcome Terminal_persistence_failure;
    log_exact_error
      entry
      "completion"
      (Keeper_approval_queue_result.storage_error_to_string error);
    quarantine_identity
      ~queue_ops
      entry
      identity
      Exact_terminal_persistence_failure
;;

let handle_validated_success
      ~queue_ops
      prepared
      ~on_summary
      (flow_success : Exact_output.flow_success)
      summary
  =
  commit_summary
    ~queue_ops
    prepared
    ~on_summary
    ~answered_by:Exact_lane_walk.Http
    (exact_identity_of_candidate (Exact_output.flow_success_candidate flow_success))
    summary
;;

let last_semantic_rejection
      (trace : semantic_rejection Exact_output.semantic_rejection_trace)
  =
  List.fold_left
    (fun _ rejection -> rejection)
    trace.first
    trace.rest
;;

let handle_semantic_exhaustion ~queue_ops (prepared : prepared_flow) trace =
  let rejection = last_semantic_rejection trace in
  let flow_success = rejection.transport_success in
  let candidate = Exact_output.flow_success_candidate flow_success in
  match rejection.rejection with
  | Semantic_provenance_mismatch ->
    record_outcome Provenance_mismatch;
    quarantine_candidate
      ~queue_ops
      prepared.entry
      candidate
      Exact_flow_execution_failed
  | Semantic_domain_invalid detail ->
    record_outcome Domain_invalid_output;
    log_exact_error prepared.entry "domain validation" detail;
    quarantine_candidate
      ~queue_ops
      prepared.entry
      candidate
      Exact_domain_invalid_output
;;

(* A record of masc's own failed. An approval that left the queue is a
   resolved source, as completion and quarantine read it: nothing is left to
   settle, and the owner's later work may drain. Any other typed queue
   rejection is deterministic and blocks the entry; any other failure leaves
   the durable state uncertain and settles it as a terminal persistence
   failure. *)
let settle_callback_failure ~queue_ops (prepared : prepared_flow) outcome cause =
  if flow_callback_source_resolved prepared.entry cause
  then record_outcome Source_resolved
  else (
    record_outcome outcome;
    match flow_callback_rejection cause with
    | Some rejection -> raise (Exact_terminalization_rejected rejection)
    | None ->
      settle_current_or_signal
        ~queue_ops
        prepared.entry
        ~reason:(flow_callback_error_to_string cause)
        ~cause:Exact_terminal_persistence_failure)
;;

(* Five distinct outcomes settle as the same [Exact_flow_execution_failed]
   quarantine cause - attempt-allocation failure, measurement-allocation failure,
   candidate exhaustion, provider execution failure and provenance mismatch - and
   the durable row keeps only that label. An operator therefore reads "Auto Judge
   exact attempt quarantined: flow_execution_failed" with no way to tell a local
   context-capacity refusal from a provider outage, while the evidence payload
   each error carries is discarded at this boundary. Observed 2026-07-28: 25
   approvals quarantined under that one label, zero occurrences of the word in
   the system log, and no metrics endpoint listening to read the per-branch
   counter [record_outcome] already writes. Each branch logs its payload through
   the AGENT_CORE renderers so the branch and the slot it died on are
   recoverable. *)
let handle_flow_error ~queue_ops (prepared : prepared_flow) = function
  | Exact_output.Flow_attempt_already_started evidence ->
    record_outcome Attempt_replay;
    log_exact_error
      prepared.entry
      "attempt replay"
      (Exact_output.flow_evidence_to_string evidence);
    settle_current_or_signal
      ~queue_ops
      prepared.entry
      ~reason:"HITL exact-output flow attempt was replayed"
      ~cause:Exact_attempt_replay
  | Exact_output.Flow_attempt_start_failed { cause; evidence; _ } ->
    record_outcome Attempt_start_failed;
    let cause_detail =
      match cause with
      | Exact_output.Call_id_generation_failed detail -> detail
    in
    log_exact_error
      prepared.entry
      "candidate attempt allocation"
      (Printf.sprintf
         "%s (%s)"
         cause_detail
         (Exact_output.flow_evidence_to_string evidence));
    settle_current_or_signal
      ~queue_ops
      prepared.entry
      ~reason:"HITL exact-output candidate attempt allocation failed"
      ~cause:Exact_flow_execution_failed
  | Exact_output.Flow_measurement_start_failed { evidence; _ } ->
    record_outcome Measurement_start_failed;
    log_exact_error
      prepared.entry
      "measurement allocation"
      (Exact_output.flow_evidence_to_string evidence);
    settle_current_or_signal
      ~queue_ops
      prepared.entry
      ~reason:"HITL exact-output measurement allocation failed"
      ~cause:Exact_flow_execution_failed
  | Exact_output.Flow_candidates_exhausted { rejection; evidence } ->
    record_outcome Candidates_exhausted;
    log_exact_error
      prepared.entry
      "candidate exhaustion before dispatch"
      (Printf.sprintf
         "%s (%s)"
         (Exact_output.candidate_rejection_to_string rejection)
         (Exact_output.flow_evidence_to_string evidence));
    settle_current_or_signal
      ~queue_ops
      prepared.entry
      ~reason:"HITL exact-output candidates exhausted before dispatch"
      ~cause:Exact_flow_execution_failed
  | Exact_output.Flow_before_measurement_dispatch_callback_failed
      { cause; _ }
  | Exact_output.Flow_measurement_terminal_callback_failed
      { cause; _ } ->
    settle_callback_failure ~queue_ops prepared Measurement_callback_failed cause
  | Exact_output.Flow_before_dispatch_callback_failed { cause; _ } ->
    settle_callback_failure ~queue_ops prepared Bind_failed cause
  | Exact_output.Flow_before_advance_callback_failed { cause; _ } ->
    settle_callback_failure ~queue_ops prepared Release_failed cause
  | Exact_output.Flow_exact_execution_failed { candidate; cause = _; evidence = _ }
    as error ->
    record_outcome Execution_failed;
    log_exact_error
      prepared.entry
      "exact execution"
      (Exact_output.flow_execution_error_to_string
         ~callback_error_to_string:flow_callback_error_to_string
         ~raw_response_to_string:Keeper_exact_flow_detail.raw_response_excerpt
         error);
    quarantine_candidate
      ~queue_ops
      prepared.entry
      candidate
      Exact_flow_execution_failed
;;

(* ── Where the walk ended ─────────────────────────────────────────────
   The walk visits one slot per step and binds each visit before the slot is
   called (RFC exact-lane-walks-one-slot-list 3.3, 3.4). When no slot
   answers, the entry settles as the last slot the walk called left it: under
   that slot's identity when it bound one, under the released identity of an
   earlier slot when it bound none, and under a held slot's identity when no
   slot bound anything (RFC-exact-lane-waits-for-a-stated-reset R5). *)

type walk_failure = (semantic_rejection, flow_callback_error) Exact_lane_slots.failure

let note_slots_held (entry : pending_approval) ~slot_id ~until =
  record_outcome Slots_held;
  Log.Keeper.warn
    ~keeper_name:entry.keeper_name
    "HITL exact-output approval_id=%s: every slot the walk passed rests for its \
     account (earliest held %s until %s); settled without a call"
    entry.id
    slot_id
    (Runtime_candidate_standing.provider_hold_until_text until)
;;

(* A held slot is a slot refused for its account's rest, minus the call. A
   quarantine needs an identity and nothing is bound, so the held slot binds
   one that never dispatched: the [held:] fingerprint and [held-hitl-] call id
   keep it apart from an identity that did. *)
let settle_held_slot ~queue_ops (prepared : prepared_flow) ~slot_id ~until =
  let entry = prepared.entry in
  note_slots_held entry ~slot_id ~until;
  let prompt_sha =
    Agent_core_sha256.(
      digest_string (cli_prompt ~context_bundle:prepared.context_bundle) |> to_hex)
  in
  let identity : exact_identity =
    { slot_id
    ; call_id = Random_id.prefixed ~prefix:"held-hitl-" ~bytes:16
    ; plan_fingerprint = "held:" ^ prompt_sha
    ; request_body_sha256 = prompt_sha
    }
  in
  let settle_unbound detail =
    log_exact_error entry "held slot bind" detail;
    settle_current_or_signal
      ~queue_ops
      entry
      ~reason:"HITL held slot could not bind its identity"
      ~cause:Exact_flow_execution_failed
  in
  match bind_exact_attempt queue_ops entry identity with
  | Ok { write_outcome = Fsync_completed; _ } ->
    quarantine_identity ~queue_ops entry identity Exact_flow_execution_failed
  | Ok { write_outcome = Visible_sync_unconfirmed detail; _ } -> settle_unbound detail
  | Error error ->
    settle_unbound (Keeper_approval_queue_result.exact_attempt_error_to_string error)
;;

let earliest_held passed =
  List.fold_left
    (fun earliest -> function
       | Exact_lane_walk.Held { slot; until } ->
         (match earliest with
          | Some (_, earliest_until) when earliest_until <= until -> earliest
          | Some _ | None -> Some (Exact_lane_slots.id slot, until))
       | Exact_lane_walk.Failed { slot = _; failure = (_ : walk_failure) } -> earliest)
    None
    passed
;;

(* The last slot the walk called bound no identity of its own. A held slot
   stands in for it only when every slot the walk passed rested for its
   account (R5); otherwise the walk ended on another failure, and that
   failure settles the entry as it would alone. *)
let settle_without_own_identity ~queue_ops prepared ~binding ~standing ~passed settle =
  match binding, standing with
  | Nothing_bound, Exact_lane_walk.Every_slot_resting ->
    (match earliest_held passed with
     | Some (slot_id, until) -> settle_held_slot ~queue_ops prepared ~slot_id ~until
     | None -> settle ())
  | Nothing_bound, Exact_lane_walk.Not_every_slot_resting
  | (Bound _ | Released _), (Exact_lane_walk.Every_slot_resting | Exact_lane_walk.Not_every_slot_resting) ->
    settle ()
;;

let cli_quarantine_cause = function
  | Keeper_lane_cli_oneshot.Invalid_json_output _
  | Keeper_lane_cli_oneshot.Invalid_domain_output _ -> Exact_domain_invalid_output
  | Keeper_lane_cli_oneshot.Unknown_runtime _
  | Keeper_lane_cli_oneshot.Not_an_official_client _
  | Keeper_lane_cli_oneshot.Execution_failed _
  | Keeper_lane_cli_oneshot.Held _ -> Exact_flow_execution_failed
;;

(* The walk ended on a CLI slot. When that slot ran its client, the identity
   the walk holds is its own: [Bound] when no slot was left after it, and
   [Released] when the slots left were all held. When it ran none, the
   released identity is an earlier slot's, and [cause] is the failed execution
   that slot settles with. *)
let settle_cli_slot ~queue_ops (prepared : prepared_flow) ~binding ~standing ~passed ~runtime_id ~detail cause =
  let entry = prepared.entry in
  record_outcome Cli_slots_exhausted;
  Log.Keeper.warn
    ~keeper_name:entry.keeper_name
    "HITL exact-output walk ended on cli slot approval_id=%s slot=%s: %s"
    entry.id
    runtime_id
    detail;
  match binding with
  | Bound identity | Released identity -> quarantine_identity ~queue_ops entry identity cause
  | Nothing_bound ->
    settle_without_own_identity ~queue_ops prepared ~binding ~standing ~passed (fun () ->
      settle_current_or_signal
        ~queue_ops
        entry
        ~reason:"HITL exact-output walk ended on a cli slot that ran no client"
        ~cause:Exact_flow_execution_failed)
;;

let settle_last_failure ~queue_ops prepared ~binding ~standing ~passed : walk_failure -> unit = function
  | Exact_lane_slots.Http_failed
      { slot_id = _; error = Exact_output.Flow_semantic_candidates_exhausted { rejections; _ } } ->
    handle_semantic_exhaustion ~queue_ops prepared rejections
  | Exact_lane_slots.Http_failed
      { slot_id = _
      ; error =
          Exact_output.Flow_execution_terminal
            { cause = Exact_output.Flow_candidates_exhausted _ as cause; _ }
      } ->
    settle_without_own_identity ~queue_ops prepared ~binding ~standing ~passed (fun () ->
      handle_flow_error ~queue_ops prepared cause)
  | Exact_lane_slots.Http_failed
      { slot_id = _
      ; error =
          Exact_output.Flow_execution_terminal
            { cause =
                ( Exact_output.Flow_attempt_already_started _
                | Exact_output.Flow_attempt_start_failed _
                | Exact_output.Flow_measurement_start_failed _
                | Exact_output.Flow_before_measurement_dispatch_callback_failed _
                | Exact_output.Flow_measurement_terminal_callback_failed _
                | Exact_output.Flow_before_dispatch_callback_failed _
                | Exact_output.Flow_before_advance_callback_failed _
                | Exact_output.Flow_exact_execution_failed _ ) as cause
            ; _
            }
      } -> handle_flow_error ~queue_ops prepared cause
  | Exact_lane_slots.Http_unfit { slot_id; reason } ->
    settle_without_own_identity ~queue_ops prepared ~binding ~standing ~passed (fun () ->
      record_outcome Candidates_exhausted;
      log_exact_error prepared.entry "slot declaration" (slot_id ^ ": " ^ reason);
      settle_current_or_signal
        ~queue_ops
        prepared.entry
        ~reason:"HITL exact-output walk ended on a slot that is not a candidate"
        ~cause:Exact_flow_execution_failed)
  | Exact_lane_slots.Cli_failed { runtime_id; failure } ->
    settle_cli_slot ~queue_ops prepared ~binding ~standing ~passed ~runtime_id
      ~detail:(Keeper_lane_cli_oneshot.failure_to_string failure)
      (cli_quarantine_cause failure)
  | Exact_lane_slots.Cli_rejected { runtime_id; rejection = Semantic_domain_invalid detail } ->
    settle_cli_slot ~queue_ops prepared ~binding ~standing ~passed ~runtime_id ~detail
      Exact_domain_invalid_output
  | Exact_lane_slots.Cli_rejected { runtime_id; rejection = Semantic_provenance_mismatch } ->
    settle_cli_slot ~queue_ops prepared ~binding ~standing ~passed ~runtime_id
      ~detail:"the answer came without a bound identity"
      Exact_flow_execution_failed
  | Exact_lane_slots.Cli_unfit { runtime_id } ->
    settle_cli_slot ~queue_ops prepared ~binding ~standing ~passed ~runtime_id
      ~detail:"the request cannot be one prompt"
      Exact_flow_execution_failed
  | Exact_lane_slots.Cli_seats_unpublished { runtime_id; provider_id } ->
    settle_cli_slot ~queue_ops prepared ~binding ~standing ~passed ~runtime_id
      ~detail:("the client account published no seats: " ^ provider_id)
      Exact_flow_execution_failed
;;

let rec last_failure = function
  | [] -> None
  | Exact_lane_walk.Failed { slot = (_ : Exact_lane_slots.t); failure } :: _ -> Some failure
  | Exact_lane_walk.Held _ :: earlier -> last_failure earlier
;;

let handle_exhausted ~queue_ops prepared ~binding ~standing passed =
  match last_failure (List.rev passed) with
  | Some failure -> settle_last_failure ~queue_ops prepared ~binding ~standing ~passed failure
  | None ->
    settle_without_own_identity ~queue_ops prepared ~binding ~standing ~passed (fun () ->
      record_outcome Candidates_exhausted;
      settle_current_or_signal
        ~queue_ops
        prepared.entry
        ~reason:"HITL exact-output walk called no slot"
        ~cause:Exact_flow_execution_failed)
;;

let handle_record_failure ~queue_ops prepared cause =
  settle_callback_failure
    ~queue_ops
    prepared
    (match cause with
     | Exact_bind_failed _ | Exact_bind_sync_unconfirmed _ -> Bind_failed
     | Exact_release_failed _ | Exact_release_sync_unconfirmed _ -> Release_failed)
    cause
;;

let handle_stopped ~queue_ops prepared
  : (semantic_rejection, flow_callback_error, unit) Exact_lane_slots.stop -> unit
  = function
  | Exact_lane_slots.Cli_rerouted _ ->
    record_outcome Execution_failed;
    settle_current_or_signal ~queue_ops prepared.entry
      ~reason:"The official client rerouted the requested turn"
      ~cause:Exact_flow_execution_failed
  | Exact_lane_slots.Http_stopped
      { slot_id = _; error = Exact_output.Flow_execution_terminal { cause; _ } } ->
    handle_flow_error ~queue_ops prepared cause
  | Exact_lane_slots.Http_stopped
      { slot_id = _; error = Exact_output.Flow_semantic_candidates_exhausted { rejections; _ } } ->
    handle_semantic_exhaustion ~queue_ops prepared rejections
  | Exact_lane_slots.Http_unstartable { slot_id; reason } ->
    record_outcome Attempt_start_failed;
    log_exact_error prepared.entry "flow identity allocation" (slot_id ^ ": " ^ reason);
    settle_current_or_signal
      ~queue_ops
      prepared.entry
      ~reason:"HITL exact-output flow identity allocation failed"
      ~cause:Exact_flow_execution_failed
  | Exact_lane_slots.Record_failed cause -> handle_record_failure ~queue_ops prepared cause
  | Exact_lane_slots.Wait_ended () -> record_outcome Source_resolved
;;
