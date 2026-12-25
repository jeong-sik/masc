(* TEL-OK: concrete wake-delivery receipts are returned to [Schedule_runner];
   the server maintenance loop logs aggregate dispatch counts for runtime
   telemetry. *)

open Result.Syntax

let terminal_dispatch_result result =
  Result.map_error
    (fun detail -> Schedule_runner.Terminal_dispatch_rejection detail)
    result
;;

let unsupported_payload_labels ~phase = [ "phase", phase ]

let record_unsupported_payload_dispatch _request rejection =
  match rejection with
  | Schedule_payload_projection.Dispatch_unsupported_kind _ ->
    Otel_metric_store.inc_counter
      Otel_metric_store.metric_schedule_payload_unsupported_total
      ~labels:(unsupported_payload_labels ~phase:"dispatch")
      ()
  | Schedule_payload_projection.Dispatch_invalid_payload _
  | Schedule_payload_projection.Dispatch_invalid_supported_payload _ -> ()
;;

include Schedule_dispatch_receipt

let accepts request =
  match Schedule_payload_projection.dispatch_view_detailed request with
  | Ok (_kind, _payload) -> Ok ()
  | Error rejection ->
    record_unsupported_payload_dispatch request rejection;
    Error (Schedule_payload_projection.dispatch_rejection_message rejection)
;;

let body_keeper_name = Keeper_schedule_input.keeper_name

let body_keeper_wake_route payload =
  Schedule_payload_projection.body_keeper_wake_route payload
;;

let record_keeper_wake_stimulus ~base_path ~keeper_name stimulus =
  try
    Keeper_reaction_ledger.record_event_queue_stimulus ~base_path ~keeper_name stimulus;
    Keeper_wake_reaction_ledger_recorded
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Keeper_wake_reaction_ledger_record_failed
      (Printf.sprintf
         "failed to persist keeper reaction ledger stimulus: %s"
         (Printexc.to_string exn))
;;

let ensure_keeper_wake_stimulus_recorded
      ~base_path
      ~keeper_name
      ~stimulus_id
      stimulus
  =
  match
    Keeper_reaction_ledger.event_queue_reaction_evidence_result
      ~base_path
      ~keeper_name
      ~stimulus_id
  with
  | Ok (Keeper_reaction_ledger.Evidence_complete { stimulus_seen = true; _ }) ->
    Keeper_wake_reaction_ledger_recorded
  | Ok (Keeper_reaction_ledger.Evidence_complete { stimulus_seen = false; _ }) ->
    record_keeper_wake_stimulus ~base_path ~keeper_name stimulus
  | Ok (Keeper_reaction_ledger.Evidence_quarantined { first_reason; _ }) ->
    Keeper_wake_reaction_ledger_record_failed
      (Printf.sprintf
         "scheduled keeper reaction ledger evidence is quarantined: %s"
         (Keeper_reaction_ledger.row_quarantine_reason_to_string first_reason))
  | Error error ->
    Keeper_wake_reaction_ledger_record_failed
      (Printf.sprintf
         "failed to read scheduled keeper reaction ledger evidence: %s"
         (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string
            error))
;;

type keeper_wake_acceptance =
  | Wake_required
  | Already_pending of string
  | Already_acked
  | Already_cancelled

let activation_deferred_of_paused_dead = function
  | Keeper_activation_readiness.Persisted_lifecycle_denied denial ->
    Keeper_wake_activation_lifecycle_denied
      (Keeper_lifecycle_admission.autonomous_denial_to_wire denial)
  | Keeper_activation_readiness.Runtime_terminal phase ->
    Keeper_wake_activation_lifecycle_denied
      ("runtime_" ^ Keeper_state_machine.phase_to_string phase)
;;

(* What the metadata store said about the Keeper a due occurrence would
   wake, read once before the durable queue is touched. *)
type owner_meta_read =
  | Owner_meta_answered of (Keeper_meta_contract.keeper_meta, string) result
      (* [Ok]: the store holds this Keeper, overlaid with its declaration.
         [Error]: the file exists but the store or the overlay failed on
         it; the string is that failure. *)
  | Owner_meta_not_current of string
      (* The store holds a file under this name that this binary does not
         decode as current. Boot re-materialises the Keeper from its
         declaration, so the stimulus is enqueued and consumed then; the
         string is the decode detail. *)
  | Owner_meta_unavailable of string
      (* The store did not answer; the string is that failure. *)

(* Whether the store was consulted for this occurrence. *)
type owner_meta_preflight =
  | Owner_meta_consulted of owner_meta_read
  | Owner_meta_not_consulted
      (* The occurrence is already terminal: activation is not required
         and its evidence reconciles without the store. *)

let owner_absent_rejection keeper_name =
  Printf.sprintf
    "scheduled keeper wake target is absent from the keeper store keeper=%s"
    keeper_name
;;

(* No file under this name rejects this occurrence: no Keeper can consume
   the stimulus, so nothing is enqueued. A recurring schedule keeps its next
   occurrence, when the owner may exist. A file the store holds but cannot
   decode as current, and a store that did not answer, keep the stimulus with
   a typed deferral rather than declaring the owner absent. *)
let read_owner_meta config keeper_name =
  match
    Executor_pool_ref.submit_strict ~name:__FUNCTION__ (fun () ->
      Keeper_meta_store.read_effective_meta_presence config keeper_name)
  with
  | Error (Executor_pool_ref.Work_failed failure) ->
    Ok
      (Owner_meta_unavailable
         ("durable keeper metadata read failed: "
          ^ Executor_pool_ref.strict_submit_error_to_string
              (Executor_pool_ref.Work_failed failure)))
  | Error
      ((Executor_pool_ref.Pool_unavailable
       | Executor_pool_ref.Caller_not_in_eio
       | Executor_pool_ref.Submission_failed _) as error) ->
    Ok
      (Owner_meta_unavailable
         ("durable keeper metadata read unavailable: "
          ^ Executor_pool_ref.strict_submit_error_to_string error))
  | Ok (Ok Keeper_meta_store.Meta_absent) ->
    Error
      (Schedule_runner.Occurrence_dispatch_rejection
         (owner_absent_rejection keeper_name))
  | Ok (Ok (Keeper_meta_store.Meta_present meta)) ->
    Ok (Owner_meta_answered (Ok meta))
  | Ok (Ok (Keeper_meta_store.Meta_not_current detail)) ->
    Ok (Owner_meta_not_current detail)
  | Ok (Error detail) -> Ok (Owner_meta_answered (Error detail))
;;

let activation_outcome_for_required_wake ~base_path ~keeper_name owner_meta =
  let classify meta_result =
    let admission =
      Keeper_owner_registry.shutdown_operation_id ~base_path ~keeper_name
    in
    let runtime =
      Keeper_activation_readiness.owner_runtime_of_registry_entry
        (Keeper_registry.get ~base_path keeper_name)
    in
    (match admission with
     | Error error ->
       Keeper_wake_activation_deferred
         (Keeper_wake_activation_owner_unknown
            (Keeper_owner_registry.lookup_error_to_string error))
     | Ok shutdown_operation_id ->
    (match
       Keeper_activation_readiness.classify_durable_demand_execution
         ~shutdown_operation_id
         ~runtime
         meta_result
     with
     | Keeper_activation_readiness.Retained_disabled
         Keeper_activation_readiness.Retained_autoboot_disabled ->
       Keeper_wake_activation_deferred
         Keeper_wake_activation_autoboot_disabled
     | Keeper_activation_readiness.Retained_disabled
         Keeper_activation_readiness.Retained_proactive_disabled ->
       Keeper_wake_activation_deferred
         Keeper_wake_activation_proactive_disabled
     | Keeper_activation_readiness.Paused_dead reason ->
       Keeper_wake_activation_deferred
         (activation_deferred_of_paused_dead reason)
     | Keeper_activation_readiness.Shutdown_fenced operation_id ->
       Keeper_wake_activation_deferred
         (Keeper_wake_activation_shutdown_fenced operation_id)
     | Keeper_activation_readiness.Unknown detail ->
       Keeper_wake_activation_deferred
         (Keeper_wake_activation_owner_unknown detail)
     | Keeper_activation_readiness.Recoverable ->
       (match runtime with
        | Keeper_activation_readiness.Owner_unregistered ->
          Keeper_wake_activation_deferred Keeper_wake_activation_unregistered
        | Keeper_activation_readiness.Owner_registered { phase; _ } ->
          Keeper_wake_activation_deferred
            (Keeper_wake_activation_not_running phase))
     | Keeper_activation_readiness.Executable ->
       (match
          Keeper_registry.wakeup_running
            ~intent:Keeper_registry.Scheduled_signal
            ~base_path
            keeper_name
        with
        | Keeper_registry.Signaled -> Keeper_wake_activation_signaled
        | Keeper_registry.Deferred_unregistered ->
          Keeper_wake_activation_deferred Keeper_wake_activation_unregistered
        | Keeper_registry.Deferred_not_running phase ->
          Keeper_wake_activation_deferred
            (Keeper_wake_activation_not_running phase)
        | Keeper_registry.Deferred_lifecycle denial ->
          Keeper_wake_activation_deferred
            (Keeper_wake_activation_lifecycle_denied
               (Keeper_lifecycle_admission.autonomous_denial_to_wire denial)))))
  in
  match owner_meta with
  | Owner_meta_unavailable detail ->
    Keeper_wake_activation_deferred (Keeper_wake_activation_owner_unknown detail)
  | Owner_meta_not_current detail ->
    Keeper_wake_activation_deferred
      (Keeper_wake_activation_owner_not_current detail)
  | Owner_meta_answered meta_result -> classify meta_result
;;

let log_activation_outcome ~schedule_id ~keeper_name = function
  | Keeper_wake_activation_signaled
  | Keeper_wake_activation_not_required -> ()
  | Keeper_wake_activation_deferred reason ->
    let reason, detail = keeper_wake_activation_deferred_reason_fields reason in
    (match detail with
     | None ->
       Log.Keeper.info
         "schedule stimulus retained without owner activation schedule_id=%s keeper=%s reason=%s"
         schedule_id
         keeper_name
         reason
     | Some detail ->
       Log.Keeper.info
         "schedule stimulus retained without owner activation schedule_id=%s keeper=%s reason=%s detail=%s"
         schedule_id
         keeper_name
         reason
         detail)
;;

let retryable_dispatch_failure detail =
  Error (Schedule_runner.Retryable_dispatch_failure detail)
;;

(* A recurring schedule advances as soon as its wake is enqueued
   ([Schedule_store.accept_running]), so while the keeper's autonomous lane
   does not run, one pending occurrence per period accumulates for one schedule
   -- 31 on 2026-09-14 -- and the turn that finally runs reads them all as one
   batch. The occurrence firing now is the current one; the earlier pending ones
   are superseded by it and are cancelled with that reason, so the queue holds
   at most one pending occurrence per schedule and every skipped firing is a
   durable cancellation rather than a silent drop. [except] keeps the row the
   current occurrence already has. *)
let supersede_earlier ~except ~base_path ~keeper_name ~now ~schedule_id ~occurrence_id =
  match
    Keeper_registry_event_queue.cancel_scheduled_wakes_result
      ?except
      ~base_path
      keeper_name
      ~applied_at:now
      ~schedule_ids:[ schedule_id ]
      ~reason:(Printf.sprintf "superseded by occurrence %s of the same schedule" occurrence_id)
  with
  | Ok 0 -> Ok ()
  | Ok superseded ->
    Log.Keeper.info
      "schedule wake superseded %d pending occurrence(s) schedule_id=%s keeper=%s occurrence=%s"
      superseded
      schedule_id
      keeper_name
      occurrence_id;
    Ok ()
  | Error detail ->
    retryable_dispatch_failure
      ("scheduled keeper wake could not supersede earlier occurrences: " ^ detail)
;;

let accept_with_recorded_stimulus
      ~base_path
      ~keeper_name
      ~stimulus_id
      stimulus
      acceptance
  =
  match
    ensure_keeper_wake_stimulus_recorded
      ~base_path
      ~keeper_name
      ~stimulus_id
      stimulus
  with
  | Keeper_wake_reaction_ledger_recorded -> Ok (acceptance, stimulus)
  | Keeper_wake_reaction_ledger_record_failed detail ->
    retryable_dispatch_failure detail
;;

let accept_keeper_wake_with_source
      ?intake_token
      ~base_path
      ~keeper_name
      ~expected_owner
      ~stimulus_id
      ~now
      ~(wake : Keeper_event_queue.scheduled_wake)
      stimulus
  =
  let* () =
    if Result.is_ok (Keeper_schedule_generation.validate_address stimulus)
       && String.equal stimulus.Keeper_event_queue.post_id stimulus_id
       && String.equal wake.occurrence_id stimulus_id
       && Keeper_event_queue_time.retained stimulus {stimulus with payload=Schedule_due wake}
    then Ok ()
    else retryable_dispatch_failure "scheduled keeper wake request identity mismatch"
  in
  let exact_stimulus_for_source source =
    Keeper_schedule_input.verify_source ~expected:stimulus source
    |> Result.map_error (fun detail -> Schedule_runner.Retryable_dispatch_failure detail)
  in
  let accept_terminal
        ~owner
        ~durable_stimulus
        ~evidence
        acceptance
    =
    let* durable_stimulus = exact_stimulus_for_source durable_stimulus in
    let* () =
      match evidence with
      | Keeper_event_queue_state.Terminal_evidence_recorded -> Ok ()
      | Keeper_event_queue_state.Terminal_evidence_pending transition_id ->
        Keeper_reaction_ledger.project_event_queue_transition_outbox_result
          ~base_path
          ~keeper_name:owner
          ~expected_transition_id:transition_id
        |> Result.map_error (fun detail ->
          Schedule_runner.Retryable_dispatch_failure detail)
    in
    accept_with_recorded_stimulus
      ~base_path
      ~keeper_name:owner
      ~stimulus_id
      durable_stimulus
      acceptance
  in
  match
    Schedule_wake_evidence.resolve ~base_path ~keeper_name ~stimulus_id
  with
  | Error detail -> retryable_dispatch_failure detail
  | Ok disposition
    when not
           (String.equal
              expected_owner
              (Schedule_wake_evidence.owner disposition)) ->
    retryable_dispatch_failure
      (Printf.sprintf
         "scheduled keeper wake owner changed while acquiring intake fence expected=%s actual=%s"
         expected_owner
         (Schedule_wake_evidence.owner disposition))
  | Ok (Schedule_wake_evidence.Transfer_projecting_at (source, target, _)) ->
    retryable_dispatch_failure
      (Printf.sprintf
         "scheduled keeper wake transfer projection pending source=%s target=%s"
         source
         target)
  | Ok (Schedule_wake_evidence.Pending_at { owner; source; source_incarnation }) ->
    (* A visible rename can predate the directory sync and cell publication.
       Revalidate under the same owner before repairing the ledger. Retrying
       admission here could resurrect an occurrence consumed in the gap. *)
    let* source = exact_stimulus_for_source (Full_source source) in
    let* () =
      Keeper_registry_event_queue.confirm_pending_stimulus_result
        ?intake_token ~base_path owner ~source_incarnation source
      |> Result.map_error (fun detail ->
          Schedule_runner.Retryable_dispatch_failure
            ("scheduled keeper wake pending confirmation failed: " ^ detail))
    in
    accept_with_recorded_stimulus
      ~base_path
      ~keeper_name:owner
      ~stimulus_id
      source
      (Already_pending owner)
  | Ok (Schedule_wake_evidence.Terminal_completed_at (owner, durable_stimulus, evidence)) ->
    accept_terminal ~owner ~durable_stimulus ~evidence Already_acked
  | Ok (Schedule_wake_evidence.Terminal_cancelled_at (owner, durable_stimulus, _, evidence)) ->
    accept_terminal ~owner ~durable_stimulus ~evidence Already_cancelled
  | Ok (Schedule_wake_evidence.Absent_at owner) when not (String.equal owner keeper_name) ->
    retryable_dispatch_failure
      (Printf.sprintf
         "scheduled keeper wake transferred owner is missing occurrence owner=%s occurrence=%s"
         owner
         stimulus_id)
  | Ok (Schedule_wake_evidence.Absent_at _) when not (Keeper_event_queue_time.finite stimulus && Float.is_finite now) ->
    (* A retry can restore its original arrival from the queue. For a new
       occurrence validate both clocks before withdrawing anything. *)
    retryable_dispatch_failure "scheduled keeper wake timestamps must be finite"
  | Ok (Schedule_wake_evidence.Absent_at _) ->
    (* Cancel first, then enqueue: if the enqueue fails, the dispatch is
       retried and the current occurrence lands then; the earlier ones were
       superseded by its firing either way. *)
    let* () =
      supersede_earlier ~except:None ~base_path ~keeper_name ~now
        ~schedule_id:wake.schedule_id ~occurrence_id:wake.occurrence_id
    in
    (match
       Keeper_registry_event_queue.enqueue_stimulus_durable_result
         ?intake_token
         ~base_path
         keeper_name
         stimulus
     with
     | Keeper_registry_event_queue.Stimulus_shutdown_reserved operation_id ->
       retryable_dispatch_failure
         ("scheduled keeper wake durable enqueue failed: "
          ^ Keeper_registry_event_queue.shutdown_reserved_detail operation_id)
     | Keeper_registry_event_queue.Stimulus_storage_error detail ->
       retryable_dispatch_failure
         ("scheduled keeper wake durable enqueue failed: " ^ detail)
     | Keeper_registry_event_queue.Stimulus_already_present ->
       (* A concurrent writer won after the absence observation. Resolve its
          stored payload and admission revision on the next attempt. *)
       retryable_dispatch_failure "scheduled keeper wake changed after the absence check"
     | Keeper_registry_event_queue.Stimulus_enqueued ->
       (match record_keeper_wake_stimulus ~base_path ~keeper_name stimulus with
        | Keeper_wake_reaction_ledger_recorded -> Ok (Wake_required, stimulus)
        | Keeper_wake_reaction_ledger_record_failed detail ->
          retryable_dispatch_failure detail))
;;

let accept_keeper_wake_occurrence ?intake_token ~base_path ~keeper_name ~expected_owner
      ~stimulus_id ~now ~wake stimulus =
  accept_keeper_wake_with_source ?intake_token ~base_path ~keeper_name ~expected_owner
    ~stimulus_id ~now ~wake stimulus |> Result.map fst
;;

(* Where a keeper-wake dispatch stopped. The Keeper's queue answers once.
   Its answer stands when a later step fails: the row is in the queue, and
   the occurrence handed over again finds it there. *)
type keeper_wake_failure =
  | Queue_not_asked of Schedule_runner.consumer_dispatch_error
  | Failed_after_queue of
      keeper_wake_acceptance * Schedule_runner.consumer_dispatch_error

let keeper_wake_intake
      config
      ~now
      (signal : Schedule_runner.wake_signal)
      (request : Schedule_domain.schedule_request)
      ~commit_acceptance
  =
  let not_asked result = Result.map_error (fun error -> Queue_not_asked error) result in
  let base_path = config.Workspace_utils.base_path in
  let* keeper_name, stimulus =
    not_asked
      (terminal_dispatch_result
         (Keeper_schedule_input.for_occurrence ~request
            ~occurrence_id:(Schedule_occurrence_id.to_string signal.occurrence_id)
            ~due_at:request.due_at ~arrived_at:now))
  in
  let* wake =
    match Keeper_event_queue.scheduled_wake stimulus with
    | Some wake -> Ok wake
    | None ->
      not_asked (terminal_dispatch_result (Error "decoded keeper wake has no scheduled source"))
  in
  let stimulus_id = Keeper_reaction_ledger.stimulus_id_of_event_queue stimulus in
  let* initial_disposition =
    match Schedule_wake_evidence.resolve ~base_path ~keeper_name ~stimulus_id with
    | Ok disposition -> Ok disposition
    | Error detail -> not_asked (retryable_dispatch_failure detail)
  in
  let intake_owner = Schedule_wake_evidence.owner initial_disposition in
  (* The store is consulted only where enqueue or owner activation can
     follow. A terminal occurrence reconciles its evidence and commits an
     acceptance without it. *)
  let* owner_meta =
    match initial_disposition with
    | Schedule_wake_evidence.Terminal_completed_at _ | Schedule_wake_evidence.Terminal_cancelled_at _ ->
      Ok Owner_meta_not_consulted
    | Schedule_wake_evidence.Pending_at _ | Schedule_wake_evidence.Absent_at _ | Schedule_wake_evidence.Transfer_projecting_at _ ->
      read_owner_meta config intake_owner
      |> Result.map (fun read -> Owner_meta_consulted read)
      |> not_asked
  in
  let dispatch_while_fenced intake_token =
    let* acceptance, stimulus =
      not_asked
        (accept_keeper_wake_with_source
           ~intake_token
           ~base_path
           ~keeper_name
           ~expected_owner:intake_owner
           ~stimulus_id
           ~now
           ~wake
           stimulus)
    in
    let after_queue result =
      Result.map_error (fun error -> Failed_after_queue (acceptance, error)) result
    in
    let occurrence_status =
      match acceptance with
      | Wake_required | Already_pending _ -> Keeper_wake_awaiting_ack
      | Already_acked -> Keeper_wake_already_acked
      | Already_cancelled -> Keeper_wake_already_cancelled
    in
    let activation_keeper_name =
      match acceptance with
      | Already_pending owner -> owner
      | Wake_required | Already_acked | Already_cancelled ->
        keeper_name
    in
    (* [accept_keeper_wake_occurrence] rejects an owner that differs from
       [intake_owner], so [owner_meta] is the activation Keeper's answer. *)
    let* activation_outcome =
      after_queue
      @@
      match acceptance, owner_meta with
      | (Already_acked | Already_cancelled), _ ->
        Ok Keeper_wake_activation_not_required
      | (Wake_required | Already_pending _), Owner_meta_consulted consulted ->
        Ok
          (activation_outcome_for_required_wake
             ~base_path
             ~keeper_name:activation_keeper_name
             consulted)
      | (Wake_required | Already_pending _), Owner_meta_not_consulted ->
        (* The occurrence was terminal when resolved and is not under the
           fence; the retry resolves it again and consults the store. *)
        retryable_dispatch_failure
          (Printf.sprintf
             "scheduled keeper wake occurrence left its terminal disposition \
              while acquiring intake fence keeper=%s occurrence=%s"
             activation_keeper_name
             stimulus_id)
    in
    (* Every outcome commits acceptance once the stimulus is durable, whatever
       happened to the owner's activation. For a paused, offline, crashed,
       restarting or draining owner the stimulus waits in its durable queue
       and the first turn of its next fiber reads it, the same way a paused
       owner reads it after resume. Nothing on the schedule side starts that
       fiber; the wake receipt names the deferral reason for the operator.
       Retrying the dispatch instead leaves the schedule to cycle
       due -> running -> due on every runner tick for as long as the owner
       stays down. Pending occurrences stay bounded per schedule: an interval
       heartbeat holds its next firing in the runner ([defer_wake]), and any
       other firing supersedes the earlier pending one
       ([accept_keeper_wake_occurrence]). *)
    log_activation_outcome
      ~schedule_id:request.schedule_id
      ~keeper_name:activation_keeper_name
      activation_outcome;
    let result_delivery_policy = match wake.result_delivery with
      | None -> Keeper_wake_result_delivery_none
      | Some _ -> Keeper_wake_result_delivery_reply_to_origin
    in
    let detail = dispatch_receipt_to_yojson
        (Keeper_wake_enqueued
          { keeper_name; schedule_instance_id = request.schedule_instance_id
          ; schedule_id = request.schedule_id
          ; urgency = Keeper_event_queue.urgency_to_string stimulus.urgency
          ; post_id = stimulus.post_id; queue = keeper_event_queue_label
          ; stimulus = Keeper_event_queue.payload_kind_label stimulus.payload
          ; stimulus_id = Some stimulus_id
          ; reaction_ledger_status = Some Keeper_wake_reaction_ledger_recorded
          ; result_delivery_policy; occurrence_status; activation_outcome })
    in
    match acceptance with
    | Wake_required
    | Already_pending _
    | Already_acked
    | Already_cancelled ->
      let* acceptance_commit = after_queue (commit_acceptance detail) in
      Ok (acceptance, Schedule_runner.Work_accepted { detail; acceptance_commit })
  in
  match
    Keeper_shutdown_intake_fence.run_durable_intake_if_open
      ~base_path
      ~keeper_name:intake_owner
      dispatch_while_fenced
  with
  | Keeper_shutdown_intake_fence.Intake_committed result -> result
  | Keeper_shutdown_intake_fence.Intake_shutdown_reserved operation_id ->
    not_asked
      (retryable_dispatch_failure
         (Printf.sprintf
            "scheduled keeper wake rejected by shutdown fence keeper=%s operation=%s"
            intake_owner
            (Keeper_shutdown_types.Operation_id.to_string operation_id)))
;;

let dispatch_keeper_wake config ~now signal request ~commit_acceptance _payload =
  match keeper_wake_intake config ~now signal request ~commit_acceptance with
  | Ok ((_ : keeper_wake_acceptance), accepted) -> Ok accepted
  | Error (Queue_not_asked error | Failed_after_queue (_, error)) -> Error error
;;

(* RFC operator-quiz §4.7. The schedule's scheduler acts with the access a
   direct masc_lane_act call of theirs would have now. The occurrence id is the
   request id of every receipt the act gets, so asking again finds them. The
   occurrence stays due until a receipt says that the act started, and then
   succeeds; what came of the act is the receipt's to say.

   The row names its scheduler and no credential. An operator's row names a
   person, also when a Keeper bears the same name. Any other row names the
   Keeper whose turn made it, or else the person or service whose call did. *)
let lane_act_scheduler (actor : Schedule_domain.actor) =
  match actor.kind with
  | Schedule_domain.Human_operator ->
    Lane_addon_sources.Operator_configuration, Keeper_access.caller_of_person actor.id
  | Schedule_domain.Automated_actor ->
    let caller =
      match Keeper_access.caller_of_keeper_turn actor.id with
      | Keeper_access.Unresolved_turn -> Keeper_access.caller_of_person actor.id
      | ( Keeper_access.Caller (_ : Auth_gate.authenticated)
        | Keeper_access.Person_keeper_turn (_ : Authz_types.Engine_name.t)
        | Keeper_access.Operator_keeper_turn
        | Keeper_access.Slack_linked_person (_ : Authz_types.User_id.t) ) as turn -> turn
    in
    Lane_addon_sources.Keeper actor.id, caller
  | Schedule_domain.System -> Lane_addon_sources.Unauthenticated, Keeper_access.Unresolved_turn
;;

let lane_act_dispatch_error = function
  | Lane_addon_action_dispatch.Scheduled_act_failed detail ->
    Schedule_runner.Retryable_dispatch_failure ("lane_act store failure: " ^ detail)
  | Lane_addon_action_dispatch.Scheduled_act_refused reason ->
    let label = Lane_addon_action_dispatch.scheduled_act_refusal_label reason in
    Schedule_runner.Occurrence_dispatch_rejection
      (match reason with
       | Lane_addon_action_dispatch.Action_refused detail -> Printf.sprintf "lane_act %s: %s" label detail
       | Lane_addon_action_dispatch.Given_up _ | Lane_addon_action_dispatch.Request_id_reused ->
         "lane_act " ^ label)
;;

(* Where the occurrence's act stands. The first question that finds a worker
   hands the act over. *)
let scheduled_lane_act config ~occurrence_id (request : Schedule_domain.schedule_request) payload =
  let* installation_id, action =
    Schedule_payload_projection.lane_act_body payload |> terminal_dispatch_result
  in
  let requester =
    Printf.sprintf "schedule:%s:%s" request.schedule_id request.scheduled_by.id
  in
  let access, keeper_caller = lane_act_scheduler request.scheduled_by in
  let* answer =
    Lane_addon_action_dispatch.scheduled_act ~config ~access ~keeper_caller
      ~requester ~declaration_id:installation_id
      ~request_id:(Schedule_occurrence_id.to_string occurrence_id) ~action
    |> Result.map_error lane_act_dispatch_error
  in
  Ok (installation_id, answer)
;;

let lane_act_hold config ~occurrence_id request =
  match Schedule_payload_projection.dispatch_view_detailed request with
  | Ok (Schedule_payload_projection.Keeper_wake, _) | Error _ -> None
  | Ok (Schedule_payload_projection.Lane_act, payload) ->
    (* A refusal and a store that did not answer are not holds: [dispatch]
       asks the same question next and reports them. *)
    Cancel_safe.protect ~on_exn:(fun (_ : exn) -> None) (fun () ->
      match scheduled_lane_act config ~occurrence_id request payload with
      | Error _ | Ok (_, Lane_addon_action_dispatch.Act_started _) -> None
      | Ok (target, Lane_addon_action_dispatch.Act_waits wait) ->
        let wait =
          match wait with
          | Lane_action_laws.Until_declarations_are_read -> Schedule_runner.Target_unread
          | Lane_action_laws.Until_a_worker_attaches -> Schedule_runner.No_worker
          | Lane_action_laws.Until_its_turn -> Schedule_runner.In_queue
        in
        Some (Schedule_runner.Target_not_started { target; wait }))
;;

let owed_lane_acts ~config =
  let owed (request : Schedule_domain.schedule_request) =
    match request.status with
    | Schedule_domain.Due | Schedule_domain.Running -> Schedule_lane_act.request_id request
    | Schedule_domain.Scheduled | Schedule_domain.Succeeded | Schedule_domain.Failed
    | Schedule_domain.Cancelled | Schedule_domain.Expired -> None
  in
  Cancel_safe.protect ~on_exn:(fun exn -> Error (Printexc.to_string exn)) (fun () ->
    match Schedule_store.read_state_observed config with
    | Ok (state, (Schedule_store.Primary_ledger | Schedule_store.Uninitialized)) ->
      Ok (List.filter_map owed state.schedules)
    (* The mirror can lag the ledger, so it cannot say what was taken back. *)
    | Ok (_, Schedule_store.Recovery_mirror _) ->
      Error "the schedule ledger is unavailable; its recovery mirror can lag it"
    | Error error -> Error (Schedule_store.read_error_to_string error))
;;

let dispatch_lane_act config (signal : Schedule_runner.wake_signal)
      (request : Schedule_domain.schedule_request) ~commit_acceptance payload
  =
  let* installation_id, answer =
    scheduled_lane_act config ~occurrence_id:signal.occurrence_id request payload
  in
  let* (receipt : Lane_addon_action.receipt) =
    match answer with
    | Lane_addon_action_dispatch.Act_started receipt -> Ok receipt
    (* The store did not answer [lane_act_hold] and answers now. *)
    | Lane_addon_action_dispatch.Act_waits _ ->
      Error (Schedule_runner.Retryable_dispatch_failure "lane_act has not started")
  in
  let detail =
    dispatch_receipt_to_yojson
      (Lane_act_handed_over
         { installation_id
         ; instance_id = receipt.instance_id
         ; request_id = receipt.request_id
         ; schedule_instance_id = request.schedule_instance_id
         ; schedule_id = request.schedule_id
         })
  in
  let* acceptance_commit = commit_acceptance detail in
  Ok (Schedule_runner.Work_accepted { detail; acceptance_commit })
;;

(* A Keeper wake whose delivery is [receipt] writes a tool-result receipt and
   queues no wake message. The outbox's own wake is the only one, so the Keeper
   hears of the schedule once, and a turn that ended on [keeper_receipt_wait]
   for this schedule continues with it. The receipt is keyed by the schedule's
   receipt key, not its id or instance id. A Keeper may pick the schedule id, so
   it can equal an Execute request id or name a schedule created again after the
   first was pruned; a run watch that settles rewrites the row under a new
   instance id. The key is in the row's body, which the settling keeps.
   [message] is what the schedule holds: for a watched run it already starts
   with the run's outcome. A receipt that is already in the outbox is not
   written again, so a retry after a failed commit leaves one. *)
let dispatch_keeper_receipt config (request : Schedule_domain.schedule_request)
      ~receipt_key ~commit_acceptance payload
  =
  let base_path = config.Workspace_utils.base_path in
  let* keeper_name = body_keeper_name payload |> terminal_dispatch_result in
  let* message =
    Schedule_payload_projection.body_required_string payload "message"
    |> terminal_dispatch_result
  in
  let* owner_meta = read_owner_meta config keeper_name in
  (* A route that cannot carry the receipt's result to a model would leave it
     unread in the outbox while the occurrence reads as delivered. *)
  let* () =
    match owner_meta with
    | Owner_meta_answered (Ok meta) ->
      (match Keeper_client_tool_outbox_wake.receipt_route meta with
       | Route_ready -> Ok ()
       | Route_unpublished ->
         retryable_dispatch_failure (Printf.sprintf "keeper %s has no published runtime route" keeper_name)
       | Route_cannot_consume ->
         terminal_dispatch_result
           (Error
              (Printf.sprintf
                 "keeper %s has a route that cannot consume receipts, so a receipt \
                  delivery would stay unread"
                 keeper_name)))
    | Owner_meta_answered (Error _)
    | Owner_meta_not_current _
    | Owner_meta_unavailable _ -> Ok ()
  in
  (* The channel stamped when the schedule was created is where the work was
     asked for; a schedule created outside a channel records none. *)
  let* origin =
    Schedule_payload_projection.body_result_delivery payload
    |> Result.map (function
      | Some channel -> channel
      | None ->
        Keeper_continuation_channel.unrouted
          "the schedule that wrote this receipt records no result destination")
    |> terminal_dispatch_result
  in
  let trace_id =
    match owner_meta with
    | Owner_meta_answered (Ok meta) -> Some meta.runtime.trace_id
    | Owner_meta_answered (Error _)
    | Owner_meta_not_current _
    | Owner_meta_unavailable _ -> None
  in
  let* () =
    Keeper_schedule_receipt.deliver
      ~base_path
      ~keeper_name
      ~origin
      ~receipt_key
      (Keeper_schedule_receipt.Delivered
         { schedule_id = request.schedule_id
         ; message
         ; made_in = Keeper_earlier_turns.of_schedule ~keeper_name request
         ; trace_id
         })
    |> Result.map_error (fun detail -> Schedule_runner.Retryable_dispatch_failure detail)
  in
  let detail =
    dispatch_receipt_to_yojson
      (Keeper_receipt_delivered
         { keeper_name
         ; schedule_instance_id = request.schedule_instance_id
         ; schedule_id = request.schedule_id
         })
  in
  let* acceptance_commit = commit_acceptance detail in
  Ok (Schedule_runner.Work_accepted { detail; acceptance_commit })
;;

(* What a tick the patchbay did not hand over means for its occurrence. One a
   later pass or another patch can answer stays due. One that no patch can
   answer ends, and a recurring schedule goes on to its next. *)
let patchbay_tick_error refusal =
  let detail = Patchbay_kept_sources.schedule_tick_refusal_to_string refusal in
  match refusal with
  | Patchbay_kept_sources.Tick_not_decided (_ : string)
  | Patchbay_kept_sources.Reply_needs_a_waking_cable ->
    Schedule_runner.Retryable_dispatch_failure detail
  | Patchbay_kept_sources.Reply_has_no_row ->
    Schedule_runner.Occurrence_dispatch_rejection detail
;;

(* How a due occurrence of a [delivery = "patchbay"] schedule reaches its
   Keeper as the patches stand now. Nothing is delivered here, so the due
   scan and the claim both ask. *)
let patchbay_tick config ~now ~occurrence_id
      (request : Schedule_domain.schedule_request) payload
  =
  let body field =
    Result.map_error (fun detail -> Schedule_runner.Retryable_dispatch_failure detail) field
  in
  let* keeper_name = body (body_keeper_name payload) in
  let* message =
    body (Schedule_payload_projection.body_required_string payload "message")
  in
  let* result_delivery =
    body (Schedule_payload_projection.body_result_delivery payload)
  in
  Patchbay_kept_sources.schedule_tick ~config ~now ~due_at:request.due_at
    ~schedule_id:request.schedule_id ~occurrence_id ~keeper_name ~message
    ~needs_reply:(Option.is_some result_delivery)
  |> Result.map_error patchbay_tick_error
;;

let dispatch_error_detail = function
  | Schedule_runner.Retryable_dispatch_failure detail
  | Schedule_runner.Occurrence_dispatch_rejection detail
  | Schedule_runner.Terminal_dispatch_rejection detail -> detail
;;

let dispatch_patchbay_tick config ~now (signal : Schedule_runner.wake_signal)
      (request : Schedule_domain.schedule_request) ~commit_acceptance payload =
  let schedule_id = request.schedule_id in
  let occurrence_id = Schedule_occurrence_id.to_string signal.occurrence_id in
  let* tick = patchbay_tick config ~now ~occurrence_id request payload in
  match tick with
  | Patchbay_kept_sources.Scheduler_wakes { wake_at; settle } ->
      if wake_at > now then
        (* The cable changed between the due scan and this claim. *)
        retryable_dispatch_failure "the selected Keeper's next tick has not arrived"
      else (
        (* The row is the scheduler's own, so its id is the occurrence. The
           cable's line says what the Keeper's queue answered, also when a
           later step of the dispatch failed. *)
        let queued = function
          | Wake_required -> Patchbay_passage.Delivered { row_id = Some occurrence_id }
          | Already_pending _ | Already_acked | Already_cancelled ->
              Patchbay_passage.Already_held { row_id = occurrence_id }
        in
        match keeper_wake_intake config ~now signal request ~commit_acceptance with
        | Ok (acceptance, accepted) ->
            settle (queued acceptance);
            Ok accepted
        | Error (Failed_after_queue (acceptance, error)) ->
            settle (queued acceptance);
            Error error
        | Error (Queue_not_asked error) ->
            settle (Patchbay_passage.Refused { detail = dispatch_error_detail error });
            Error error)
  | Patchbay_kept_sources.Tick_only { deliver } ->
      let retryable result =
        Result.map_error (fun detail -> Schedule_runner.Retryable_dispatch_failure detail) result
      in
      let* keeper_name = retryable (body_keeper_name payload) in
      let* queued = retryable (deliver ()) in
      (* Deliver first: a pass can leave no row, and the earlier one then stays
         the schedule's last word. If the cancellation fails, the tick is
         handed over again and finds its own row there. *)
      let* () =
        if queued
        then
          supersede_earlier ~except:(Some occurrence_id)
            ~base_path:config.Workspace_utils.base_path ~keeper_name ~now ~schedule_id
            ~occurrence_id
        else Ok ()
      in
      let detail =
        dispatch_receipt_to_yojson
          (Patchbay_tick_emitted
             { schedule_id; schedule_instance_id = request.schedule_instance_id; occurrence_id })
      in
      let* acceptance_commit = commit_acceptance detail in
      Ok (Schedule_runner.Work_accepted { detail; acceptance_commit })
;;

let dispatch config ~now signal request ~commit_acceptance =
  match Schedule_payload_projection.dispatch_view_detailed request with
  | Error rejection ->
    Error
      (Schedule_runner.Terminal_dispatch_rejection
         (Schedule_payload_projection.dispatch_rejection_message rejection))
  | Ok (kind, payload) ->
    (match kind with
     | Schedule_payload_projection.Keeper_wake ->
       let* route = body_keeper_wake_route payload |> terminal_dispatch_result in
       (match route with
        | Schedule_payload_projection.Queue_route ->
          dispatch_keeper_wake config ~now signal request ~commit_acceptance payload
        | Schedule_payload_projection.Patchbay_route ->
          dispatch_patchbay_tick config ~now signal request ~commit_acceptance payload
        | Schedule_payload_projection.Receipt_route receipt_key ->
          dispatch_keeper_receipt
            config
            request
            ~receipt_key
            ~commit_acceptance
            payload)
     | Schedule_payload_projection.Lane_act ->
       dispatch_lane_act config signal request ~commit_acceptance payload)
;;

let cancel_keeper_schedules config ~keeper_name =
  let should_cancel (request : Schedule_domain.schedule_request) =
    match Schedule_payload_projection.dispatch_view_detailed request with
    | Ok (Schedule_payload_projection.Keeper_wake, payload) ->
      (match body_keeper_name payload with
       | Error _ -> false
       | Ok target -> String.equal target keeper_name)
    (* A Lane action acts as its scheduler ([lane_act_scheduler]), so one a
       Keeper scheduled ends with that Keeper. *)
    | Ok (Schedule_payload_projection.Lane_act, _) ->
      (match request.scheduled_by.kind with
       | Schedule_domain.Automated_actor -> String.equal request.scheduled_by.id keeper_name
       | Schedule_domain.Human_operator | Schedule_domain.System -> false)
    | Error _ -> false
  in
  (* Cancel propagation (task-370): run the queue drain inside
     [Schedule_store.cancel_matching] under the ledger lock, after primary
     authority is verified and any [Running] schedule has refused the call,
     and before the ledger rows turn [Cancelled]. *)
  let withdraw_queued_wakes matched =
    let schedule_ids =
      List.map (fun (request : Schedule_domain.schedule_request) -> request.schedule_id) matched
    in
    let applied_at = Unix.gettimeofday () in
    match
      Keeper_registry_event_queue.cancel_scheduled_wakes_result
        ~base_path:config.Workspace_utils.base_path
        keeper_name
        ~applied_at
        ~schedule_ids
        ~reason:"schedule cancelled; enqueued utterance withdrawn"
    with
    | Ok 0 -> Ok ()
    | Ok n ->
      Log.Keeper.info
        "cancel_keeper_schedules: withdrew %d pending queue stimulus for \
         keeper=%s"
        n
        keeper_name;
      Ok ()
    | Error detail -> Error detail
  in
  Schedule_store.cancel_matching config ~withdraw_queued_wakes ~should_cancel
;;

(* Self-clock heartbeat schedules (#36213). A [result_delivery = None] interval
   schedule tracks no per-occurrence deliverable — it only wakes the keeper — so
   firing a fresh occurrence while the previous one is still unconsumed just
   piles the keeper's queue: emission runs on the wall clock, consumption on the
   keeper's turn cadence, and a keeper that cannot keep up accumulates one
   occurrence per period without bound (msx-retro-mania reached 30 on
   2026-09-14). Holding the schedule at its current due until the keeper drains
   the pending occurrence makes emission track consumption: at most one pending
   occurrence per instance, and [next_due_after ~now] then skips missed ticks to
   a single catch-up rather than backfilling them. The row of a cable that
   carried an occurrence counts like the scheduler's own.

   Only heartbeat interval schedules self-clock. A schedule that delivers a
   result, and every non-interval kind, keeps firing on each due; each new
   firing supersedes the earlier pending occurrence of the same schedule
   ([supersede_earlier]). The pending
   check reads the keeper's own event queue (the authoritative unconsumed
   signal), so it does not depend on the reaction-ledger ack transition. A read
   failure is fail-open (fire as before) so a transient read never starves
   the schedule. *)
let self_clock_holds config ~occurrence_id (request : Schedule_domain.schedule_request) =
  match request.Schedule_domain.recurrence with
  | Schedule_domain.Interval _ ->
    (match Schedule_payload_projection.result_delivery request with
     | Ok None ->
       (match Schedule_payload_projection.wake_keeper_name request with
        | None -> false
        | Some keeper_name ->
          let base_path = config.Workspace_utils.base_path in
          let module Queue = Keeper_event_queue_persistence in
          (* Enqueue can commit before activation or the schedule's acceptance
             fails. Retrying that exact occurrence repairs the remaining work;
             only an earlier occurrence holds a new wake back. *)
          let earlier =
            Keeper_schedule_row.left_by config
              ~except:(Schedule_occurrence_id.to_string occurrence_id)
              ~covers:(fun ~schedule_instance_id ~schedule_id:(_ : string) ->
                String.equal schedule_instance_id request.schedule_instance_id)
          in
          (match earlier, Queue.delivery_view_result ~base_path ~keeper_name ~order:`Queue with
           | Error _, _ | _, Error _ -> false
           | Ok earlier, Ok view ->
             List.exists
               (fun (selection : Keeper_event_queue_state.pending_selection) ->
                  earlier selection.source)
               (Queue.outstanding view)))
     | Ok (Some _) | Error _ -> false)
  | Schedule_domain.One_shot | Schedule_domain.Daily _ | Schedule_domain.Cron _ -> false
;;

(* A fenced Keeper refuses every intake. Dispatching would mark the schedule
   [Running], and a purge's completion cannot cancel a [Running] schedule, so
   the hold keeps it [Due] (#34642). The fence checked is the requested
   Keeper's; a wake transferred elsewhere is still refused at dispatch by its
   resolved owner's fence. *)
let target_intake_fence_hold config (request : Schedule_domain.schedule_request) =
  match Schedule_payload_projection.wake_keeper_name request with
  | None -> None
  | Some keeper_name ->
    Keeper_shutdown_intake_fence.shutdown_operation_id
      ~base_path:config.Workspace_utils.base_path
      ~keeper_name
    |> Option.map (fun operation_id ->
      Schedule_runner.Target_intake_fenced
        { target = keeper_name
        ; fence_owner = Keeper_shutdown_types.Operation_id.to_string operation_id
        })
;;

(* Once per tick and per fenced Keeper, after the tick has settled every
   schedule, ask the operation that holds the fence to walk its finalization
   again. The fence is read again here rather than parsed back from the hold,
   so the ask goes to whoever holds it now. It rides on the tick that already
   found the hold, so it adds no clock of its own. *)
let fenced_targets (held : Schedule_runner.held list) =
  held
  |> List.filter_map (fun ({ reason; _ } : Schedule_runner.held) ->
    match reason with
    | Schedule_runner.Target_intake_fenced { target; _ } -> Some target
    | Schedule_runner.Previous_occurrence_unconsumed | Schedule_runner.Waiting_until _
    | Schedule_runner.Target_not_started _ -> None)
  |> List.sort_uniq String.compare
;;

let resume_fenced_owners config ~newly_held held =
  let newly_fenced_targets = fenced_targets newly_held in
  fenced_targets held
  |> List.iter (fun keeper_name ->
    match
      Keeper_shutdown_intake_fence.shutdown_operation_id
        ~base_path:config.Workspace_utils.base_path
        ~keeper_name
    with
    | None -> ()
    | Some operation_id ->
      (match
       Keeper_shutdown_runtime.redrive_finalization ~config ~keeper_name ~operation_id
       with
       | Ok ( Keeper_shutdown_runtime.Redrive_started
            | Keeper_shutdown_runtime.Redrive_already_active ) -> ()
       | Ok (Keeper_shutdown_runtime.Redrive_not_in_process phase) ->
         if List.mem keeper_name newly_fenced_targets
         then
           Log.Keeper.warn
             "held schedule cannot resume its fence owner in this process: keeper=%s operation=%s phase=%s"
             keeper_name
             (Keeper_shutdown_types.Operation_id.to_string operation_id)
             (Keeper_shutdown_types.phase_to_string phase)
       | Error error ->
         Log.Keeper.warn
           "held schedule could not ask its fence owner to resume: keeper=%s operation=%s error=%s"
           keeper_name
           (Keeper_shutdown_types.Operation_id.to_string operation_id)
           (Keeper_shutdown_runtime.redrive_error_to_string error)))
;;

let patchbay_tick_hold config ~now ~occurrence_id request =
  let module P = Schedule_payload_projection in
  match P.dispatch_view_detailed request with
  | Ok (P.Keeper_wake, payload) when body_keeper_wake_route payload = Ok P.Patchbay_route ->
      let occurrence_id = Schedule_occurrence_id.to_string occurrence_id in
      (match patchbay_tick config ~now ~occurrence_id request payload with
       | Ok (Patchbay_kept_sources.Scheduler_wakes { wake_at; settle = _ }) when wake_at > now ->
           Some (Schedule_runner.Waiting_until wake_at)
       | Ok (Patchbay_kept_sources.Scheduler_wakes _ | Patchbay_kept_sources.Tick_only _) | Error _ -> None)
  | Ok (P.Keeper_wake, _) | Ok (P.Lane_act, _) | Error _ -> None
;;

let defer_wake config ~now ~occurrence_id request =
  match target_intake_fence_hold config request with
  | Some _ as fenced -> fenced
  | None ->
    if self_clock_holds config ~occurrence_id request
    then Some Schedule_runner.Previous_occurrence_unconsumed
    else (
      match patchbay_tick_hold config ~now ~occurrence_id request with
      | Some _ as hold -> hold
      | None -> lane_act_hold config ~occurrence_id request)
;;

let consumer : Schedule_runner.consumer =
  { accepts; dispatch; defer_wake; may_have_begun = Schedule_lane_act.may_have_begun }
;;
