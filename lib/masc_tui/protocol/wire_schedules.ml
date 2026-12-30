open Result.Syntax
open Json_decode_fields

(* Active schedules only: the Keepers list reads each keeper's next due time
   from this list, and ended one-shot rows outnumber live ones by about
   twenty to one, so a mixed first page leaves most keepers out. *)
let schedules_path ?cursor () =
  Scheduled_automation_page_graphql_query.get_path ~active_only:true
    ~payload_target:None ~cursor

type schedule_status =
  | Sched_scheduled
  | Sched_due
  | Sched_running
  | Sched_succeeded
  | Sched_failed
  | Sched_cancelled
  | Sched_expired

(* Read from the server's wake statuses (Schedule_contract_values.wake_status).
   A failed wake carries its reason in the wake's [error] field, which may be
   absent. [Wake_never] is the TUI's own state for a schedule with no wake yet. *)
type wake_disposition =
  | Wake_succeeded
  | Wake_failed of string option
  | Wake_running
  | Wake_never

type schedule_turn_result =
  | Turn_completed | Turn_checkpointed | Turn_input_required | Turn_cancelled
  | Turn_skipped | Turn_failed | Turn_rested

type schedule_reaction_stage = Schedule_contract_values.reaction_projection_status =
  | Reaction_conflicting_terminal_evidence
  | Reaction_matched_terminal_cancelled
  | Reaction_matched_consumed_ack
  | Reaction_matched_turn_finished
  | Reaction_matched_turn_started
  | Reaction_matched_stimulus
  | Reaction_not_found
  | Reaction_quarantined
  | Reaction_read_error
  | Reaction_missing_stimulus_id
  | Reaction_invalid_stimulus_id
  | Reaction_unrecognized_receipt

type schedule_queue_status = Schedule_contract_values.queue_projection_status =
  | Queue_matched_pending
  | Queue_retained_terminal_wake
  | Queue_withdrawn_at_cancel
  | Queue_not_found
  | Queue_matched_terminal_completed
  | Queue_matched_terminal_cancelled
  | Queue_terminal_projection_pending
  | Queue_transfer_projection_pending
  | Queue_evidence_invalid
  | Queue_read_error
  | Queue_unrecognized_receipt

type schedule_reaction = {
  stage : schedule_reaction_stage;
  outcome : schedule_turn_result option;
  turn_started_at : float option;
  turn_finished_at : float option;
  acked_at : float option;
  cancelled_at : float option;
  reason : string option;
}

type schedule_payload_text = Schedule_prompt of string | Schedule_action of string

type schedule_hold_reason =
  | Hold_waiting_until
  | Hold_schedule_ledger_unavailable
  | Hold_keeper_queue_unavailable
  | Hold_previous_occurrence_unconsumed
  | Hold_target_intake_fenced
  | Hold_target_unread
  | Hold_no_worker
  | Hold_in_queue

type schedule_run = {
  planned_at : float option;
  dispatch_started_at : float option;
  dispatch_finished_at : float option;
  dispatch : wake_disposition;
  reaction : schedule_reaction option;
}

type schedule_observation = {
  requested_at : float option;
  created_at : float option;
  edited_at : float option;
  scheduled_by : string option;
  payload_text : schedule_payload_text option;
  last_run : schedule_run option;
  queue : schedule_queue_status option;
  hold_reason : schedule_hold_reason option;
}

type schedule_row = {
  schedule_instance_id : string;
  schedule_id : string;
  status : schedule_status;
  source : string;
  due_at_unix : float;
  next_due_at_unix : float option;
  recurrence_kind : string;
  recurrence_summary : string;
  payload_kind : string option;
  payload_support : string;
  payload_target : string option;
  payload_keeper_name : string option;
  payload_summary : string option;
  last_wake_unix : float option;
  last_disposition : wake_disposition;
  observation : schedule_observation option;
}

type schedule_page_query = {
  active_only : bool;
  keeper : string option;
  cursor : string option;
  generation : int;
}

type schedule_history_query = {
  schedule_id : string;
  instance_id : string;
  generation : int;
}

type schedule_page = {
  rows : schedule_row list;
  next_cursor : string option;
  total : int option;
  active : int option;
  due : int option;
  delivered : int option;
  dispatch_failed : int option;
}

type schedule_history = {
  request : schedule_row;
  runs : schedule_run list;
  prior_runs : schedule_run list;
  retention : int option;
}

let schedule_page_path (query : schedule_page_query) =
  Scheduled_automation_page_graphql_query.get_path ~active_only:query.active_only
    ~payload_target:
      (Option.map (fun keeper -> "keeper:" ^ keeper) query.keeper)
    ~cursor:query.cursor

let schedule_history_path (query : schedule_history_query) =
  Scheduled_automation_detail_graphql_query.get_path
    ~schedule_id:query.schedule_id

let sched_nonblank ~field raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then
    Error (Printf.sprintf "field %S must not be blank" field)
  else Ok trimmed

let sched_opt_nonblank = function
  | None -> None
  | Some raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then None else Some trimmed

let sched_nonneg_int ~field value =
  if value < 0 then
    Error (Printf.sprintf "field %S must not be negative" field)
  else Ok value

let sched_finite_float ~field value =
  if Float.is_finite value then Ok value
  else Error (Printf.sprintf "field %S must be a finite number" field)

let sched_opt_finite_float ~field = function
  | None -> Ok None
  | Some f ->
      let* checked = sched_finite_float ~field f in
      Ok (Some checked)

let decode_lane_act_action_json raw =
  try Yojson.Safe.pretty_to_string (Yojson.Safe.from_string raw)
  with Yojson.Json_error _ -> raw

let make_schedule_reaction ~prefix ~stage ~outcome ~turn_started_at
    ~turn_finished_at ~acked_at ~cancelled_at ~reason =
  let* turn_started_at =
    sched_opt_finite_float ~field:(prefix ^ ".turnStartedRecordedAt")
      turn_started_at
  in
  let* turn_finished_at =
    sched_opt_finite_float ~field:(prefix ^ ".turnFinishedRecordedAt")
      turn_finished_at
  in
  let* acked_at =
    sched_opt_finite_float ~field:(prefix ^ ".eventQueueAckRecordedAt") acked_at
  in
  let* cancelled_at =
    sched_opt_finite_float ~field:(prefix ^ ".eventQueueCancelledRecordedAt")
      cancelled_at
  in
  Ok
    {
      stage;
      outcome;
      turn_started_at;
      turn_finished_at;
      acked_at;
      cancelled_at;
      reason = sched_opt_nonblank reason;
    }

let make_schedule_run ~prefix ~due_at ~started_at ~finished_at ~dispatch
    ~reaction =
  let* planned_at = sched_finite_float ~field:(prefix ^ ".dueAt") due_at in
  let* dispatch_started_at =
    sched_finite_float ~field:(prefix ^ ".startedAt") started_at
  in
  let* dispatch_finished_at =
    sched_opt_finite_float ~field:(prefix ^ ".finishedAt") finished_at
  in
  Ok
    {
      planned_at = Some planned_at;
      dispatch_started_at = Some dispatch_started_at;
      dispatch_finished_at;
      dispatch;
      reaction;
    }

let make_schedule_row ~prefix ~schedule_instance_id ~schedule_id ~status ~source
    ~scheduled_by_id ~requested_at ~created_at ~edited_at ~due_at ~next_due_at
    ~recurrence_kind ~recurrence_summary ~payload_kind ~payload_support
    ~payload_target ~payload_keeper_name ~payload_summary ~payload_text
    ~last_run ~queue ~hold_reason =
  let* schedule_instance_id =
    sched_nonblank ~field:(prefix ^ ".scheduleInstanceId") schedule_instance_id
  in
  let* schedule_id =
    sched_nonblank ~field:(prefix ^ ".scheduleId") schedule_id
  in
  let* requested_at =
    sched_finite_float ~field:(prefix ^ ".requestedAt") requested_at
  in
  let* created_at =
    sched_opt_finite_float ~field:(prefix ^ ".createdAt") created_at
  in
  let* edited_at =
    sched_opt_finite_float ~field:(prefix ^ ".editedAt") edited_at
  in
  let* due_at_unix = sched_finite_float ~field:(prefix ^ ".dueAt") due_at in
  let* next_due_at_unix =
    sched_opt_finite_float ~field:(prefix ^ ".nextDueAt") next_due_at
  in
  let* recurrence_kind =
    sched_nonblank ~field:(prefix ^ ".recurrenceKind") recurrence_kind
  in
  let observation =
    {
      requested_at = Some requested_at;
      created_at;
      edited_at;
      scheduled_by = sched_opt_nonblank (Some scheduled_by_id);
      payload_text;
      last_run;
      queue;
      hold_reason;
    }
  in
  let last_wake_unix, last_disposition =
    match last_run with
    | None -> (None, Wake_never)
    | Some run ->
        ( (match run.dispatch_finished_at with
          | Some _ as finished -> finished
          | None -> run.dispatch_started_at),
          run.dispatch )
  in
  Ok
    {
      schedule_instance_id;
      schedule_id;
      status;
      source;
      due_at_unix;
      next_due_at_unix;
      recurrence_kind;
      recurrence_summary;
      payload_kind = sched_opt_nonblank payload_kind;
      payload_support;
      payload_target = sched_opt_nonblank payload_target;
      payload_keeper_name = sched_opt_nonblank payload_keeper_name;
      payload_summary = sched_opt_nonblank payload_summary;
      last_wake_unix;
      last_disposition;
      observation = Some observation;
    }

let page_schedule_status = function
  | Scheduled_automation_page_graphql_t.Sched_scheduled -> Sched_scheduled
  | Scheduled_automation_page_graphql_t.Sched_due -> Sched_due
  | Scheduled_automation_page_graphql_t.Sched_running -> Sched_running
  | Scheduled_automation_page_graphql_t.Sched_succeeded -> Sched_succeeded
  | Scheduled_automation_page_graphql_t.Sched_failed -> Sched_failed
  | Scheduled_automation_page_graphql_t.Sched_cancelled -> Sched_cancelled
  | Scheduled_automation_page_graphql_t.Sched_expired -> Sched_expired

let page_schedule_source = function
  | Scheduled_automation_page_graphql_t.Src_operator_request ->
      "operator_request"
  | Scheduled_automation_page_graphql_t.Src_automated_request ->
      "automated_request"
  | Scheduled_automation_page_graphql_t.Src_system_request -> "system_request"

let page_payload_support = function
  | Scheduled_automation_page_graphql_t.Support_supported -> "supported"
  | Scheduled_automation_page_graphql_t.Support_unsupported -> "unsupported"
  | Scheduled_automation_page_graphql_t.Support_unknown -> "unknown"

let page_wake_disposition ~error = function
  | Scheduled_automation_page_graphql_t.Wake_running -> Wake_running
  | Scheduled_automation_page_graphql_t.Wake_succeeded -> Wake_succeeded
  | Scheduled_automation_page_graphql_t.Wake_failed -> Wake_failed error

let page_turn_disposition = function
  | Scheduled_automation_page_graphql_t.Turn_completed -> Turn_completed
  | Scheduled_automation_page_graphql_t.Turn_checkpointed -> Turn_checkpointed
  | Scheduled_automation_page_graphql_t.Turn_input_required ->
      Turn_input_required
  | Scheduled_automation_page_graphql_t.Turn_cancelled -> Turn_cancelled
  | Scheduled_automation_page_graphql_t.Turn_skipped -> Turn_skipped
  | Scheduled_automation_page_graphql_t.Turn_failed -> Turn_failed
  | Scheduled_automation_page_graphql_t.Turn_rested -> Turn_rested

let page_reaction_stage = function
  | Scheduled_automation_page_graphql_t.Rx_conflicting_terminal_evidence ->
      Reaction_conflicting_terminal_evidence
  | Scheduled_automation_page_graphql_t.Rx_matched_terminal_cancelled ->
      Reaction_matched_terminal_cancelled
  | Scheduled_automation_page_graphql_t.Rx_matched_consumed_ack ->
      Reaction_matched_consumed_ack
  | Scheduled_automation_page_graphql_t.Rx_matched_turn_finished ->
      Reaction_matched_turn_finished
  | Scheduled_automation_page_graphql_t.Rx_matched_turn_started ->
      Reaction_matched_turn_started
  | Scheduled_automation_page_graphql_t.Rx_matched_stimulus ->
      Reaction_matched_stimulus
  | Scheduled_automation_page_graphql_t.Rx_not_found -> Reaction_not_found
  | Scheduled_automation_page_graphql_t.Rx_quarantined -> Reaction_quarantined
  | Scheduled_automation_page_graphql_t.Rx_read_error -> Reaction_read_error
  | Scheduled_automation_page_graphql_t.Rx_missing_stimulus_id ->
      Reaction_missing_stimulus_id
  | Scheduled_automation_page_graphql_t.Rx_invalid_stimulus_id ->
      Reaction_invalid_stimulus_id
  | Scheduled_automation_page_graphql_t.Rx_unrecognized_receipt ->
      Reaction_unrecognized_receipt

let page_queue_status = function
  | Scheduled_automation_page_graphql_t.Q_matched_pending ->
      Queue_matched_pending
  | Scheduled_automation_page_graphql_t.Q_retained_terminal_wake ->
      Queue_retained_terminal_wake
  | Scheduled_automation_page_graphql_t.Q_withdrawn_at_cancel ->
      Queue_withdrawn_at_cancel
  | Scheduled_automation_page_graphql_t.Q_not_found -> Queue_not_found
  | Scheduled_automation_page_graphql_t.Q_matched_terminal_completed ->
      Queue_matched_terminal_completed
  | Scheduled_automation_page_graphql_t.Q_matched_terminal_cancelled ->
      Queue_matched_terminal_cancelled
  | Scheduled_automation_page_graphql_t.Q_terminal_projection_pending ->
      Queue_terminal_projection_pending
  | Scheduled_automation_page_graphql_t.Q_transfer_projection_pending ->
      Queue_transfer_projection_pending
  | Scheduled_automation_page_graphql_t.Q_evidence_invalid ->
      Queue_evidence_invalid
  | Scheduled_automation_page_graphql_t.Q_read_error -> Queue_read_error
  | Scheduled_automation_page_graphql_t.Q_unrecognized_receipt ->
      Queue_unrecognized_receipt

let page_payload_text = function
  | Scheduled_automation_page_graphql_t.ScheduleKeeperWakeDefinition { message }
    ->
      Some (Schedule_prompt message)
  | Scheduled_automation_page_graphql_t.ScheduleLaneActDefinition { action_json }
    ->
      Some (Schedule_action (decode_lane_act_action_json action_json))
  | Scheduled_automation_page_graphql_t.ScheduleOpaquePayloadDefinition _ ->
      None

let page_hold_reason = function
  | Scheduled_automation_page_graphql_t.ScheduleHoldConsumptionUnavailable {source} ->
      (match source with
       | Scheduled_automation_page_graphql_t.Schedule_ledger -> Hold_schedule_ledger_unavailable
       | Scheduled_automation_page_graphql_t.Keeper_queue -> Hold_keeper_queue_unavailable)
  | Scheduled_automation_page_graphql_t.ScheduleHoldWaitingUntil _ ->
      Hold_waiting_until
  | Scheduled_automation_page_graphql_t.ScheduleHoldPreviousOccurrenceUnconsumed
      _ ->
      Hold_previous_occurrence_unconsumed
  | Scheduled_automation_page_graphql_t.ScheduleHoldTargetIntakeFenced _ ->
      Hold_target_intake_fenced
  | Scheduled_automation_page_graphql_t.ScheduleHoldTargetNotStarted { wait } ->
      (match wait with
       | Scheduled_automation_page_graphql_t.Wait_target_unread ->
           Hold_target_unread
       | Scheduled_automation_page_graphql_t.Wait_no_worker -> Hold_no_worker
       | Scheduled_automation_page_graphql_t.Wait_in_queue -> Hold_in_queue)

let decode_page_schedule_wake
    (w : Scheduled_automation_page_graphql_t.schedule_wake) =
  let* reaction =
    match w.keeper_reaction_evidence with
    | None -> Ok None
    | Some (ev : Scheduled_automation_page_graphql_t.schedule_reaction_evidence)
      ->
        make_schedule_reaction
          ~prefix:"scheduledAutomation.requests[].lastWake.keeperReactionEvidence"
          ~stage:(page_reaction_stage ev.status)
          ~outcome:
            (Option.map page_turn_disposition ev.turn_finished_disposition)
          ~turn_started_at:ev.turn_started_recorded_at
          ~turn_finished_at:ev.turn_finished_recorded_at
          ~acked_at:ev.event_queue_ack_recorded_at
          ~cancelled_at:ev.event_queue_cancelled_recorded_at ~reason:ev.reason
        |> Result.map Option.some
  in
  make_schedule_run ~prefix:"scheduledAutomation.requests[].lastWake"
    ~due_at:w.due_at ~started_at:w.started_at ~finished_at:w.finished_at
    ~dispatch:
      (page_wake_disposition ~error:(sched_opt_nonblank w.error) w.status)
    ~reaction

let decode_page_schedule_row
    (r : Scheduled_automation_page_graphql_t.schedule_request) =
  let* last_run =
    match r.last_wake with
    | None -> Ok None
    | Some w -> decode_page_schedule_wake w |> Result.map Option.some
  in
  let queue =
    Option.map
      (fun (q : Scheduled_automation_page_graphql_t.schedule_queue_evidence) ->
        page_queue_status q.status)
      r.keeper_queue_evidence
  in
  let hold_reason =
    Option.map
      (fun (h : Scheduled_automation_page_graphql_t.schedule_runner_hold) ->
        page_hold_reason h.reason)
      r.runner_hold
  in
  make_schedule_row ~prefix:"scheduledAutomation.requests[]"
    ~schedule_instance_id:r.schedule_instance_id ~schedule_id:r.schedule_id
    ~status:(page_schedule_status r.status)
    ~source:(page_schedule_source r.source)
    ~scheduled_by_id:r.scheduled_by.actor_id ~requested_at:r.requested_at
    ~created_at:r.created_at ~edited_at:r.edited_at ~due_at:r.due_at
    ~next_due_at:r.next_due_at ~recurrence_kind:r.recurrence_kind
    ~recurrence_summary:r.recurrence_summary ~payload_kind:r.payload_kind
    ~payload_support:(page_payload_support r.payload_support)
    ~payload_target:r.payload_target ~payload_keeper_name:r.payload_keeper_name
    ~payload_summary:r.payload_summary
    ~payload_text:(page_payload_text r.definition)
    ~last_run ~queue ~hold_reason

let decode_schedule_page json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Scheduled_automation_page_graphql_t.query_root) =
    try
      Ok
        (Scheduled_automation_page_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("scheduledAutomation GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("scheduledAutomation GraphQL JSON error: " ^ msg)
  in
  match root.Scheduled_automation_page_graphql_t.scheduled_automation with
  | Scheduled_automation_page_graphql_t.ScheduledAutomationPage page ->
      let* rows =
        decode_list "scheduledAutomation.requests" decode_page_schedule_row
          page.requests
      in
      let* total =
        sched_nonneg_int ~field:"scheduledAutomation.requestCount"
          page.request_count
      in
      let* active =
        sched_nonneg_int ~field:"scheduledAutomation.fsm.activeCount"
          page.fsm.active_count
      in
      let* due =
        sched_nonneg_int ~field:"scheduledAutomation.counts.due" page.counts.due
      in
      let* delivered =
        sched_nonneg_int ~field:"scheduledAutomation.wakeCounts.succeeded"
          page.wake_counts.succeeded
      in
      let* dispatch_failed =
        sched_nonneg_int ~field:"scheduledAutomation.wakeCounts.failed"
          page.wake_counts.failed
      in
      Ok
        {
          rows;
          next_cursor = sched_opt_nonblank page.next_cursor;
          total = Some total;
          active = Some active;
          due = Some due;
          delivered = Some delivered;
          dispatch_failed = Some dispatch_failed;
        }
  | Scheduled_automation_page_graphql_t.ScheduledAutomationUnavailable { detail }
    ->
      Error detail
  | Scheduled_automation_page_graphql_t.ScheduledAutomationInvalidCursor
      { detail } ->
      Error ("schedule cursor rejected: " ^ detail)
  | Scheduled_automation_page_graphql_t.ScheduledAutomationInvalidId { detail }
    ->
      Error detail
  | Scheduled_automation_page_graphql_t.ScheduledAutomationNotFound _ ->
      Error "schedule is no longer in the ledger"
  | Scheduled_automation_page_graphql_t.ScheduledAutomationDetail _ ->
      Error "expected ScheduledAutomationPage, got ScheduledAutomationDetail"

let decode_schedules_snapshot json =
  decode_schedule_page json
  |> Result.map (fun page -> (page.rows, page.next_cursor))

let detail_schedule_status = function
  | Scheduled_automation_detail_graphql_t.Sched_scheduled -> Sched_scheduled
  | Scheduled_automation_detail_graphql_t.Sched_due -> Sched_due
  | Scheduled_automation_detail_graphql_t.Sched_running -> Sched_running
  | Scheduled_automation_detail_graphql_t.Sched_succeeded -> Sched_succeeded
  | Scheduled_automation_detail_graphql_t.Sched_failed -> Sched_failed
  | Scheduled_automation_detail_graphql_t.Sched_cancelled -> Sched_cancelled
  | Scheduled_automation_detail_graphql_t.Sched_expired -> Sched_expired

let detail_schedule_source = function
  | Scheduled_automation_detail_graphql_t.Src_operator_request ->
      "operator_request"
  | Scheduled_automation_detail_graphql_t.Src_automated_request ->
      "automated_request"
  | Scheduled_automation_detail_graphql_t.Src_system_request -> "system_request"

let detail_payload_support = function
  | Scheduled_automation_detail_graphql_t.Support_supported -> "supported"
  | Scheduled_automation_detail_graphql_t.Support_unsupported -> "unsupported"
  | Scheduled_automation_detail_graphql_t.Support_unknown -> "unknown"

let detail_wake_disposition ~error = function
  | Scheduled_automation_detail_graphql_t.Wake_running -> Wake_running
  | Scheduled_automation_detail_graphql_t.Wake_succeeded -> Wake_succeeded
  | Scheduled_automation_detail_graphql_t.Wake_failed -> Wake_failed error

let detail_turn_disposition = function
  | Scheduled_automation_detail_graphql_t.Turn_completed -> Turn_completed
  | Scheduled_automation_detail_graphql_t.Turn_checkpointed -> Turn_checkpointed
  | Scheduled_automation_detail_graphql_t.Turn_input_required ->
      Turn_input_required
  | Scheduled_automation_detail_graphql_t.Turn_cancelled -> Turn_cancelled
  | Scheduled_automation_detail_graphql_t.Turn_skipped -> Turn_skipped
  | Scheduled_automation_detail_graphql_t.Turn_failed -> Turn_failed
  | Scheduled_automation_detail_graphql_t.Turn_rested -> Turn_rested

let detail_reaction_stage = function
  | Scheduled_automation_detail_graphql_t.Rx_conflicting_terminal_evidence ->
      Reaction_conflicting_terminal_evidence
  | Scheduled_automation_detail_graphql_t.Rx_matched_terminal_cancelled ->
      Reaction_matched_terminal_cancelled
  | Scheduled_automation_detail_graphql_t.Rx_matched_consumed_ack ->
      Reaction_matched_consumed_ack
  | Scheduled_automation_detail_graphql_t.Rx_matched_turn_finished ->
      Reaction_matched_turn_finished
  | Scheduled_automation_detail_graphql_t.Rx_matched_turn_started ->
      Reaction_matched_turn_started
  | Scheduled_automation_detail_graphql_t.Rx_matched_stimulus ->
      Reaction_matched_stimulus
  | Scheduled_automation_detail_graphql_t.Rx_not_found -> Reaction_not_found
  | Scheduled_automation_detail_graphql_t.Rx_quarantined -> Reaction_quarantined
  | Scheduled_automation_detail_graphql_t.Rx_read_error -> Reaction_read_error
  | Scheduled_automation_detail_graphql_t.Rx_missing_stimulus_id ->
      Reaction_missing_stimulus_id
  | Scheduled_automation_detail_graphql_t.Rx_invalid_stimulus_id ->
      Reaction_invalid_stimulus_id
  | Scheduled_automation_detail_graphql_t.Rx_unrecognized_receipt ->
      Reaction_unrecognized_receipt

let detail_queue_status = function
  | Scheduled_automation_detail_graphql_t.Q_matched_pending ->
      Queue_matched_pending
  | Scheduled_automation_detail_graphql_t.Q_retained_terminal_wake ->
      Queue_retained_terminal_wake
  | Scheduled_automation_detail_graphql_t.Q_withdrawn_at_cancel ->
      Queue_withdrawn_at_cancel
  | Scheduled_automation_detail_graphql_t.Q_not_found -> Queue_not_found
  | Scheduled_automation_detail_graphql_t.Q_matched_terminal_completed ->
      Queue_matched_terminal_completed
  | Scheduled_automation_detail_graphql_t.Q_matched_terminal_cancelled ->
      Queue_matched_terminal_cancelled
  | Scheduled_automation_detail_graphql_t.Q_terminal_projection_pending ->
      Queue_terminal_projection_pending
  | Scheduled_automation_detail_graphql_t.Q_transfer_projection_pending ->
      Queue_transfer_projection_pending
  | Scheduled_automation_detail_graphql_t.Q_evidence_invalid ->
      Queue_evidence_invalid
  | Scheduled_automation_detail_graphql_t.Q_read_error -> Queue_read_error
  | Scheduled_automation_detail_graphql_t.Q_unrecognized_receipt ->
      Queue_unrecognized_receipt

let detail_payload_text = function
  | Scheduled_automation_detail_graphql_t.ScheduleKeeperWakeDefinition
      { message } ->
      Some (Schedule_prompt message)
  | Scheduled_automation_detail_graphql_t.ScheduleLaneActDefinition
      { action_json } ->
      Some (Schedule_action (decode_lane_act_action_json action_json))
  | Scheduled_automation_detail_graphql_t.ScheduleOpaquePayloadDefinition _ ->
      None

let detail_hold_reason = function
  | Scheduled_automation_detail_graphql_t.ScheduleHoldConsumptionUnavailable {source} ->
      (match source with
       | Scheduled_automation_detail_graphql_t.Schedule_ledger -> Hold_schedule_ledger_unavailable
       | Scheduled_automation_detail_graphql_t.Keeper_queue -> Hold_keeper_queue_unavailable)
  | Scheduled_automation_detail_graphql_t.ScheduleHoldWaitingUntil _ ->
      Hold_waiting_until
  | Scheduled_automation_detail_graphql_t
    .ScheduleHoldPreviousOccurrenceUnconsumed _ ->
      Hold_previous_occurrence_unconsumed
  | Scheduled_automation_detail_graphql_t.ScheduleHoldTargetIntakeFenced _ ->
      Hold_target_intake_fenced
  | Scheduled_automation_detail_graphql_t.ScheduleHoldTargetNotStarted { wait }
    ->
      (match wait with
       | Scheduled_automation_detail_graphql_t.Wait_target_unread ->
           Hold_target_unread
       | Scheduled_automation_detail_graphql_t.Wait_no_worker -> Hold_no_worker
       | Scheduled_automation_detail_graphql_t.Wait_in_queue -> Hold_in_queue)

let decode_detail_schedule_wake ~prefix
    (w : Scheduled_automation_detail_graphql_t.schedule_wake) =
  let* reaction =
    match w.keeper_reaction_evidence with
    | None -> Ok None
    | Some
        (ev : Scheduled_automation_detail_graphql_t.schedule_reaction_evidence)
      ->
        make_schedule_reaction
          ~prefix:(prefix ^ ".keeperReactionEvidence")
          ~stage:(detail_reaction_stage ev.status)
          ~outcome:
            (Option.map detail_turn_disposition ev.turn_finished_disposition)
          ~turn_started_at:ev.turn_started_recorded_at
          ~turn_finished_at:ev.turn_finished_recorded_at
          ~acked_at:ev.event_queue_ack_recorded_at
          ~cancelled_at:ev.event_queue_cancelled_recorded_at ~reason:ev.reason
        |> Result.map Option.some
  in
  make_schedule_run ~prefix ~due_at:w.due_at ~started_at:w.started_at
    ~finished_at:w.finished_at
    ~dispatch:
      (detail_wake_disposition ~error:(sched_opt_nonblank w.error) w.status)
    ~reaction

let decode_detail_schedule_row
    (r : Scheduled_automation_detail_graphql_t.schedule_request) =
  let* last_run =
    match r.last_wake with
    | None -> Ok None
    | Some w ->
        decode_detail_schedule_wake
          ~prefix:"scheduledAutomation.request.lastWake" w
        |> Result.map Option.some
  in
  let queue =
    Option.map
      (fun (q : Scheduled_automation_detail_graphql_t.schedule_queue_evidence) ->
        detail_queue_status q.status)
      r.keeper_queue_evidence
  in
  let hold_reason =
    Option.map
      (fun (h : Scheduled_automation_detail_graphql_t.schedule_runner_hold) ->
        detail_hold_reason h.reason)
      r.runner_hold
  in
  make_schedule_row ~prefix:"scheduledAutomation.request"
    ~schedule_instance_id:r.schedule_instance_id ~schedule_id:r.schedule_id
    ~status:(detail_schedule_status r.status)
    ~source:(detail_schedule_source r.source)
    ~scheduled_by_id:r.scheduled_by.actor_id ~requested_at:r.requested_at
    ~created_at:r.created_at ~edited_at:r.edited_at ~due_at:r.due_at
    ~next_due_at:r.next_due_at ~recurrence_kind:r.recurrence_kind
    ~recurrence_summary:r.recurrence_summary ~payload_kind:r.payload_kind
    ~payload_support:(detail_payload_support r.payload_support)
    ~payload_target:r.payload_target ~payload_keeper_name:r.payload_keeper_name
    ~payload_summary:r.payload_summary
    ~payload_text:(detail_payload_text r.definition)
    ~last_run ~queue ~hold_reason

let decode_schedule_history (query : schedule_history_query) json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Scheduled_automation_detail_graphql_t.query_root) =
    try
      Ok
        (Scheduled_automation_detail_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("scheduledAutomation detail GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("scheduledAutomation detail GraphQL JSON error: " ^ msg)
  in
  match root.Scheduled_automation_detail_graphql_t.scheduled_automation with
  | Scheduled_automation_detail_graphql_t.ScheduledAutomationNotFound _ ->
      Error "schedule is no longer in the ledger"
  | Scheduled_automation_detail_graphql_t.ScheduledAutomationUnavailable
      { detail }
  | Scheduled_automation_detail_graphql_t.ScheduledAutomationInvalidId
      { detail } ->
      Error detail
  | Scheduled_automation_detail_graphql_t.ScheduledAutomationInvalidCursor
      { detail } ->
      Error ("schedule cursor rejected: " ^ detail)
  | Scheduled_automation_detail_graphql_t.ScheduledAutomationPage _ ->
      Error "expected ScheduledAutomationDetail, got ScheduledAutomationPage"
  | Scheduled_automation_detail_graphql_t.ScheduledAutomationDetail detail ->
      let* echoed =
        sched_nonblank ~field:"scheduledAutomation.scheduleId" detail.schedule_id
      in
      let* request = decode_detail_schedule_row detail.request in
      if
        not
          (String.equal echoed query.schedule_id
          && String.equal request.schedule_id query.schedule_id
          && String.equal request.schedule_instance_id query.instance_id)
      then Error "schedule changed; refresh the schedule list"
      else
        let* retention =
          sched_nonneg_int
            ~field:"scheduledAutomation.wakeRetentionPerSchedule"
            detail.wake_retention_per_schedule
        in
        let decode_run ~prior ~prefix
            (w : Scheduled_automation_detail_graphql_t.schedule_wake) =
          let* schedule_id =
            sched_nonblank ~field:(prefix ^ ".scheduleId") w.schedule_id
          in
          let* instance_id =
            sched_nonblank ~field:(prefix ^ ".scheduleInstanceId")
              w.schedule_instance_id
          in
          let is_current = String.equal instance_id query.instance_id in
          if
            (not (String.equal schedule_id query.schedule_id))
            || Bool.equal is_current prior
          then Error "schedule run belongs to a different schedule instance"
          else decode_detail_schedule_wake ~prefix w
        in
        let* runs =
          decode_list "scheduledAutomation.wakes"
            (decode_run ~prior:false ~prefix:"scheduledAutomation.wakes[]")
            detail.wakes
        in
        let* prior_runs =
          decode_list "scheduledAutomation.priorWakes"
            (decode_run ~prior:true ~prefix:"scheduledAutomation.priorWakes[]")
            detail.prior_wakes
        in
        let runs =
          match (runs, Option.bind request.observation (fun o -> o.last_run)) with
          | ({ reaction = None; _ } as first) :: rest, Some latest ->
              { first with reaction = latest.reaction } :: rest
          | [], _ | _ :: _, None | { reaction = Some _; _ } :: _, Some _ -> runs
        in
        Ok { request; runs; prior_runs; retention = Some retention }

type schedule_repeat = Schedule_recurrence.recurrence =
  | One_shot
  | Interval of { interval_sec : int }
  | Daily of { hour : int; minute : int; second : int; timezone : string }
  | Cron of { expression : string; timezone : string }

type local_date = string

let local_date text =
  Option.map (fun _ -> text) (Schedule_recurrence.start_date text)

type schedule_start =
  | Next_occurrence
  | After_seconds of int
  | From_date of local_date

let fresh_schedule_id = Schedule_contract_values.fresh_schedule_id

type schedule_create_request = {
  schedule_id : string;
  keeper_name : string;
  message : string;
  first_run : schedule_start;
  repeat : schedule_repeat;
}

let recurrence_error_say =
  let say = Masc_tui_core.Say.make in
  function
  | Schedule_recurrence.Nonpositive_interval ->
      say ~ko:"반복 간격은 1초 이상으로 적으세요."
        ~en:"Set a repeat interval of at least one second."
  | Schedule_recurrence.Hour_out_of_range ->
      say ~ko:"시는 00부터 23까지 입력하세요." ~en:"Use an hour from 00 to 23."
  | Schedule_recurrence.Minute_out_of_range ->
      say ~ko:"분은 00부터 59까지 입력하세요." ~en:"Use minutes from 00 to 59."
  | Schedule_recurrence.Second_out_of_range ->
      say ~ko:"초는 00부터 59까지 입력하세요." ~en:"Use seconds from 00 to 59."
  | Schedule_recurrence.Unsupported_timezone ->
      say ~ko:"시간대는 America/New_York처럼 지역 이름이나 UTC, KST, +09:00처럼 시차로 적으세요."
        ~en:"Use an IANA region like America/New_York or a fixed clock like UTC, KST or +09:00."
  | Schedule_recurrence.Invalid_cron _ ->
      say ~ko:"숫자와 간격을 확인하세요. 예) cron */15 9-17 * * 1-5 KST"
        ~en:"Check values and steps. Try cron */15 9-17 * * 1-5 KST."
  | Schedule_recurrence.Impossible_date ->
      say ~ko:"해당하는 날짜가 없습니다. 월과 일을 확인하세요."
        ~en:"No date matches. Check the month and day."

let make_schedule_create ~schedule_id ~keeper_name ~message ~first_run ~repeat =
  let keeper_name = String.trim keeper_name and message = String.trim message in
  let* () =
    if String.trim schedule_id = "" || String.trim schedule_id <> schedule_id
       || keeper_name = "" || message = "" then
      Error (Masc_tui_core.Say.make ~ko:"예약 번호와 Keeper, 메시지를 확인하세요."
               ~en:"Check the schedule id, Keeper and message.")
    else Ok ()
  in
  let* repeat =
    Schedule_recurrence.check_recurrence_shape repeat |> Result.map_error recurrence_error_say
  in
  let* () =
    match first_run with
    | After_seconds delay ->
        if delay > 0 then Ok ()
        else
          Error
            (Masc_tui_core.Say.make ~ko:"첫 실행까지의 시간은 1초 이상이어야 합니다."
               ~en:"The first delay must be at least one second.")
    | Next_occurrence | From_date _ -> (
        match repeat with
        | Daily _ | Cron _ -> Ok ()
        | One_shot | Interval _ ->
            Error
              (Masc_tui_core.Say.make
                 ~ko:"once와 every는 첫 실행까지의 시간을 10m처럼 적으세요."
                 ~en:"Enter a first delay such as 10m for once or every."))
  in
  Ok { schedule_id; keeper_name; message; first_run; repeat }

let encode_schedule_create (req : schedule_create_request) =
  let due =
    match req.first_run with
    | Next_occurrence -> []
    | After_seconds seconds -> [ ("due_in_sec", `Int seconds) ]
    | From_date date -> [ ("recurrence_start_date", `String date) ]
  in
  let settings =
    match req.repeat with
    | One_shot -> []
    | Interval { interval_sec } ->
        [ ("recurrence_interval_sec", `Int interval_sec) ]
    | Daily { hour; minute; second; timezone } ->
        [
          ("recurrence_hour", `Int hour);
          ("recurrence_minute", `Int minute);
          ("recurrence_second", `Int second);
          ("recurrence_timezone", `String timezone);
        ]
    | Cron { expression; timezone } ->
        [
          ("recurrence_cron", `String expression);
          ("recurrence_timezone", `String timezone);
        ]
  in
  `Assoc
    ([
       ("schedule_id", `String req.schedule_id);
       ("keeper_name", `String req.keeper_name);
       ("message", `String req.message);
       ("recurrence_kind", `String (Schedule_recurrence.recurrence_kind_to_string req.repeat));
     ]
    @ due @ settings)

type first_due_check = Checked | Calendar_unverified of string

type schedule_receipt = {
  created_instance : string;
  first_due : first_due_check;
}

(* This form never supplies requested_at_unix, so the server records the
   same dispatch clock it uses to compute due_in_sec and calendar starts. *)
let check_first_due (req : schedule_create_request) ~requested_at ~due_at =
  let compare_due expected =
    if Float.equal expected due_at then Ok Checked
    else Error "the first due time differs from the submitted schedule"
  in
  let calendar ?from_date () =
    match Schedule_recurrence.calendar_occurrence ?from_date ~now:requested_at req.repeat with
    | Ok expected when Float.equal expected due_at -> Ok Checked
    | Ok _ ->
        (match req.repeat with
         | Daily { timezone; _ } | Cron { timezone; _ } when Schedule_calendar.is_region timezone ->
             Ok (Calendar_unverified timezone)
         | One_shot | Interval _ | Daily _ | Cron _ ->
             Error "the first due time differs from the submitted rule")
    | Error (Schedule_calendar.Unavailable_zone { timezone; _ }) ->
        Ok (Calendar_unverified timezone)
    | Error Schedule_calendar.No_future_occurrence ->
        Error "the calendar has no matching occurrence"
  in
  match req.first_run with
  | After_seconds delay -> compare_due (requested_at +. Float.of_int delay)
  | Next_occurrence -> calendar ()
  | From_date day ->
      match Schedule_recurrence.start_date day with
      | Some from_date -> calendar ~from_date ()
      | None -> Error "invalid schedule start day"

let decode_created_row (req : schedule_create_request) row =
  let open Wire_common in
  let* () = require_string_value row "schedule_id" req.schedule_id in
  let* created_instance = required_nonblank_string row "schedule_instance_id" in
  let* () = require_string_value row "schedule_instance_id" created_instance in
  let* () = require_string_value row "status"
      (Schedule_contract_values.schedule_status_to_string Scheduled) in
  let* _created_at = required_nonnegative_float row "created_at" in
  let* cancellation = required_member row "cancellation" in
  let* edited_at = required_member row "edited_at" in
  let* prior = required_list_field row "prior_instance_ids" in
  let* () =
    if cancellation = `Null && member "cancelled_at" row = `Null && edited_at = `Null
       && prior = [] then Ok ()
    else Error "the schedule was already edited or cancelled"
  in
  let* payload = required_object_field row "payload" in
  let* () = require_string_value payload "kind" Schedule_contract_values.keeper_wake_kind in
  let* body = required_object_field payload "body" in
  let* () = require_string_value body "keeper_name" req.keeper_name in
  let* () = require_string_value body "message" req.message in
  let* rule = required_object_field row "recurrence" in
  let* () =
    if Yojson.Safe.equal rule (Schedule_recurrence.recurrence_to_yojson req.repeat) then Ok ()
    else Error "the schedule has a different repeat rule"
  in
  let* requested_at = required_nonnegative_float row "requested_at" in
  let* due_at = required_nonnegative_float row "due_at" in
  let* next = required_nonnegative_float row "next_due_at" in
  if due_at <= requested_at || due_at > Schedule_calendar.max_unix_seconds
     || not (Float.equal due_at next) then Error "inconsistent first due time"
  else
    let* first_due = check_first_due req ~requested_at ~due_at in
    Ok { created_instance; first_due }

let decode_schedule_create req json =
  let* () = Wire_common.require_write_ok json in
  let* row = required_object_field json "data" in
  decode_created_row req row

type schedule_outcome =
  | Registered of schedule_receipt
  | Already_registered
  | Review_existing
  | Id_reserved

let decode_schedule_conflict (req : schedule_create_request) json =
  let open Wire_common in
  let* ok = required_bool_field json "ok" in
  let* data = required_object_field json "data" in
  let* () = require_string_value data "status" "error" in
  let* () = require_string_value data "error_kind"
      (Schedule_contract_values.refusal_kind_to_string Refusal_schedule_already_exists) in
  let* () = require_string_value data "schedule_id" req.schedule_id in
  if ok || has_field json "success" && required_bool_field json "success" <> Ok false then
    Error "contradictory schedule refusal"
  else
    match required_nonblank_string data "existing_instance_id" with
    | Error _ -> Ok Id_reserved
    | Ok instance ->
        match decode_created_row req (member "existing" data) with
        | Ok { first_due = Checked; created_instance } ->
            if String.equal created_instance instance then Ok Already_registered
            else Ok Review_existing
        | Ok { first_due = Calendar_unverified _; _ } | Error _ -> Ok Review_existing
