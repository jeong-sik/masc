(** Work domain wire codecs: Goals (strict [goal_phase], rejecting legacy
    [status]), Tasks ([task_status] + [goal_id] link checks), Verifications &
    Criterion Reviews, Schedules, Approvals/Asks Inbox, and Fleet Candle Ledger. *)

open Masc_tui_core

val planning_path : string
val execution_tasks_path : string
val goal_confirmation_path : string
val goal_confirmation_get_path : goal_id:string -> string
val task_link_goal_path : task_id:string -> string
val verification_requests_path :
  view:[ `Pending | `All ] -> limit:int -> offset:int -> string
val verification_verdict_path : string
val schedules_path : ?cursor:string -> unit -> string
(** [GET /graphql] path of [Query.scheduledAutomation(activeOnly: true, cursor:)]. *)

val keeper_asks_path : ?keeper:string -> ?include_resolved:bool -> unit -> string
(** [GET /graphql] path of [Query.keeperAsks(keeper:, includeResolved:)]. *)
val keeper_ask_answer_path : string
val keeper_tool_approvals_path : string
val keeper_tool_approval_path : string
val gate_path : string
(** [GET /graphql] path of [Query.dashboardGate]. *)
val gate_resolve_path : string
val gate_mode_path : string
val gate_external_mode_path : string
val gate_rules_delete_path : string
val gate_retry_path : string
val gate_tool_events_path : ?window_minutes:int -> unit -> string
val keeper_tool_approval_mode_path : string
val tool_approval_modes_path : string
val hitl_late_approval_attempts_path : string
val hitl_late_approval_restore_path : string
val hitl_approval_recover_path : approval_id:string -> string
val candle_ledger_path : ?limit:int -> unit -> string
val harness_health_path : string
val verification_evidence_path :
  task_id:string -> verification_id:string -> string
val verification_summary_path : string
val verification_specs_path : string
val verification_tlc_results_path : string

(** {1 Goals (Strict [goal_phase], Legacy [status] Forbidden)} *)

type goal_resumable =
  | Resume_executing
  | Resume_verifying
  | Resume_awaiting_confirmation

type goal_phase =
  | Executing
  | Verifying
  | Awaiting_confirmation
  | Completed
  | Dropped
  | Paused of goal_resumable
  | Blocked of goal_resumable

type goal_action =
  | Request_complete
  | Drop
  | Reopen
  | Pause
  | Resume
  | Block
  | Unblock

type goal_criterion_verdict =
  | Criterion_pending
  | Criterion_valid
  | Criterion_invalid of string
  | Criterion_unavailable of string

type goal = {
  id : string;
  title : string;
  phase : goal_phase;
  priority : int;
  due_date : string option;
  measure : string;
  procedure : string;
  criterion_revision : string option;
  criterion_verdict : goal_criterion_verdict;
  last_review_note : string option;
  last_review_at : string option;
  created_at : string option;
  updated_at : string option;
  linked_task_count : int Observed.t;
}

type expected_workspace = {
  base_path : string;
  masc_root : string;
}

val encode_expected_workspace : expected_workspace -> Yojson.Safe.t
(** Encode [{"base_path": ..., "masc_root": ...}] for workspace precondition checks. *)

type goal_confirmation_request = {
  goal_id : string;
  criterion_revision : string;
  request_id : string;
  verification_run_id : string;
  expected_workspace : expected_workspace;
  expected_operator_id : string;
  expected_runtime_instance_id : string;
}

type goal_confirmation_proof_state =
  | Proof_proven
  | Human_confirmed
  | Proof_pending
  | Proof_no_record
  | Proof_state_other of string

val goal_confirmation_proof_state_to_string :
  goal_confirmation_proof_state -> string

type goal_confirmation_proof = {
  goal_id : string;
  criterion_revision : string;
  request_id : string option;
  verification_run_id : string option;
  inspection_operator_id : string;
  state : goal_confirmation_proof_state;
}

val goal_phase_to_string : goal_phase -> string

val encode_goal_transition :
  goal_id:string ->
  action:goal_action ->
  note:string option ->
  expected_workspace:expected_workspace ->
  Yojson.Safe.t
(** Body for [POST /api/v1/tools/masc_goal_transition]. The route refuses a
    transition whose body does not name the workspace the operator saw. *)

val encode_goal_confirmation : goal_confirmation_request -> Yojson.Safe.t
(** Encode strict allowlist request body for [POST /api/v1/goals/confirmation]. *)

val decode_goal_confirmation :
  Yojson.Safe.t -> (goal_confirmation_proof, string) result
(** Decode [GET /api/v1/goals/confirmation] proof fields for modal prefill. *)

type goal_measure_direction =
  | At_least
  | At_most

type goal_measure =
  | Measure_done_when of { condition : string }
  | Measure_count of {
      noun : string;
      total : int;
    }
  | Measure_quantity of {
      unit : string;
      direction : goal_measure_direction;
      target : float;
    }

val parse_goal_measure_input :
  kind:string -> spec:string -> (goal_measure, string) result
(** Parse operator modal fields into a closed {!goal_measure} matching
    [config/tools/masc_goal_upsert.toml] ([done_when], [count], [quantity]). *)

val encode_goal_upsert :
  ?id:string ->
  title:string ->
  ?measure:goal_measure ->
  procedure:string ->
  ?priority:int ->
  ?due_date:string ->
  ?expected_workspace:expected_workspace ->
  unit ->
  Yojson.Safe.t
(** Arguments object for MCP [masc_goal_upsert]. Strictly omits [status] and
    [phase], because the tool's declaration refuses keys it does not name. *)

type mcp_tool_ack = Accepted | Refused of string

val decode_mcp_tool_call_ack : Yojson.Safe.t -> (mcp_tool_ack, string) result
(** Distinguish a tool or JSON-RPC refusal from a malformed reply. *)

(** {1 Tasks & Goal Link Checks} *)

type task_status =
  | Todo
  | Claimed of { assignee : string; claimed_at : string }
  | InProgress of { assignee : string; started_at : string }
  | AwaitingVerification of {
      assignee : string;
      started_at : string;
      submitted_at : string;
      verification_id : string;
    }
  | Done of {
      assignee : string;
      completed_at : string;
      notes : string option;
    }
  | Cancelled of {
      cancelled_by : string;
      cancelled_at : string;
      reason : string option;
    }

type task_goal_link =
  | Unlinked
  | Linked of string

type rejection_delivery = Shared_types.Completion_rejection_delivery.t =
  | Awaiting_delivery
  | Delivered
(** The server's own words for the delivery: one definition writes them on
    the row and reads them here. *)

type unanswered_rejection = {
  committed_at : string;
  delivery : rejection_delivery;
}
(** A rejection nobody has answered. The server's backlog holds one from the
    verdict until the Task is submitted again, completed, cancelled, deleted
    or put back to Todo, and writes it on the Task's row. *)

type task = {
  id : string;
  title : string;
  description : string option;
  priority : int;
  status : task_status;
  goal_link : task_goal_link;
  created_at : string option;
  updated_at : string option;
  unanswered_rejection : unanswered_rejection option;
      (** [None] for a Task whose latest verdict is not such a rejection. A
          row whose field is neither null nor an object with a commit time
          and a known delivery does not decode. *)
}

type planning_snapshot = {
  goals : goal list;
  tasks : task list;
}

type task_backlog_counts = {
  todo : int;
  claimed : int;
  in_progress : int;
  awaiting_verification : int;
  done_total : int;
  cancelled : int;
}

val decode_task : Yojson.Safe.t -> (task, string) result

val check_goal_link_assignable : task -> (unit, string) result
(** Per constitution [goal_link]: goalless tasks may be linked once; tasks
    already carrying a [goal_id] are refused with [Already_assigned]. *)

val encode_task_cancel :
  task_id:string ->
  reason:string option ->
  expected_workspace:expected_workspace ->
  Yojson.Safe.t
(** Body for [POST /api/v1/dashboard/tasks/cancel]: [task_id], the trimmed
    [reason] when it is not blank, and the required [expected_workspace]. *)

type task_transition_action =
  | Task_claim
  | Task_start
  | Task_release
  | Task_submit_for_verification

val task_transition_action_of_string : string -> task_transition_action option

val encode_task_create :
  title:string ->
  priority:int ->
  ?description:string ->
  ?goal_id:string ->
  ?expected_workspace:expected_workspace ->
  unit ->
  Yojson.Safe.t
(** Arguments object for MCP [masc_add_task]. *)

val encode_task_transition :
  task_id:string ->
  action:task_transition_action ->
  ?notes:string ->
  ?expected_workspace:expected_workspace ->
  unit ->
  Yojson.Safe.t
(** Arguments object for MCP [masc_transition]. *)

val encode_task_link_goal :
  goal_id:string -> expected_workspace:expected_workspace -> Yojson.Safe.t
(** Strict 2-field allowlist body for [POST /api/v1/tasks/:task_id/link-goal]. *)

val decode_planning_graphql :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (planning_snapshot * task_backlog_counts, string) result
(** Decode a [GET /graphql?query=...] response for {!Planning_graphql_query.query}
    via {!Planning_graphql_normalize} and the [atdgen] reader generated from
    [planning_graphql.atd]. Returns the snapshot (with [tasks = []] and
    [linked_task_count = Observed.Unreported], enriched from execution tasks)
    alongside aggregate [taskBacklog] counts, or an explicit error on GraphQL
    errors or [GoalStoreUnavailable]. *)

val decode_tasks_graphql : Yojson.Safe.t -> (task list, string) result
(** Decode a [GET /graphql?query=...] response for {!Tasks_graphql_query.query}
    via {!Planning_graphql_normalize} and the [atdgen] reader generated from
    [tasks_graphql.atd], returning an explicit error on GraphQL errors or
    [TasksBacklogUnavailable]. *)

val enrich_planning_with_tasks :
  observed_at:Clock.Mono.t ->
  planning_snapshot ->
  task list ->
  planning_snapshot
(** Attach decoded tasks onto a planning snapshot and populate missing
    [linked_task_count] fields on goals from matching [Linked goal_id] tasks. *)

(** {1 Verifications & Criterion Reviews} *)

type review_observation_state =
  | Review_unobserved
  | Review_running
  | Review_approved
  | Review_rejected
  | Review_unavailable
  | Review_not_reviewed
  | Review_commit_failed
  | Review_execution_pending
  | Review_execution_repair_required
  | Review_failed
  | Review_cancelled
  | Review_superseded

type review_observation = {
  state : review_observation_state;
  detail : string;
  actor : string;
}

type submission_gap = Submission_unavailable of string

type submitted_evidence = Submitted of string list | Submission_gap of submission_gap

type verification_outcome =
  | Verification_passed
  | Verification_rejected
  | Verification_pending
  | Verification_without_verdict
  | Verification_superseded

type verification_request = {
  request_id : string;
  task_id : string;
  task_title : string;
  submitted_by : string;
  created_at_unix : float option;
  completion_contract : string list;
  required_artifacts : string list;
  submitted_evidence : submitted_evidence;
  evidence_projection_error : string option;
  review_observation : review_observation option;
}

val verification_outcome : verification_request -> verification_outcome
(** Only an observed reviewer decision can pass or reject a request.
    [Verification_without_verdict] is a review that stopped before a decision
    was committed. [Verification_superseded] is not one of those: the reviewer
    reached a verdict after another authority had already closed the Task. *)

val other_evidence_error : verification_request -> string option
(** Aggregate read warning not already described by the submission gap. *)

val submitted_evidence_json : submitted_evidence -> Yojson.Safe.t

type operator_verdict =
  | Verdict_approve
  | Verdict_reject of { reason : string }

type verification_backlog_issue =
  | Backlog_recovered of string
  | Backlog_unreadable of string

type verification_coverage = {
  backlog_issue : verification_backlog_issue option;
  awaiting_unresolved_total : int option;
  unreadable_total : int option;
  truncated : bool;
}

type verification_snapshot = {
  requests : verification_request list;
  coverage : verification_coverage;
}

val decode_verification_snapshot :
  Yojson.Safe.t -> (verification_snapshot, string) result

val encode_verification_verdict :
  task_id:string ->
  verification_id:string ->
  verdict:operator_verdict ->
  notes:string option ->
  Yojson.Safe.t
(** Encode strict allowlist request body for [POST /api/v1/verification/verdict]. *)

(** {1 Schedules ([Query.scheduledAutomation])} *)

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

(* Read from Shared_types.Turn_finished_disposition, the words the server writes. *)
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
(** The server's own words for [keeper_reaction_evidence.projection_status]:
    one definition writes them on the row and reads them here. *)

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
(** The server's own words for [keeper_queue_evidence.projection_status]. *)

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
  hold_reason : string option;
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


val schedule_page_path : schedule_page_query -> string
(** [GET /graphql] path of [Query.scheduledAutomation] page reads. *)

val schedule_history_path : schedule_history_query -> string
(** [GET /graphql] path of [Query.scheduledAutomation(scheduleId:)] detail reads. *)

val decode_schedule_page : Yojson.Safe.t -> (schedule_page, string) result
(** Decode a GraphQL [Query.scheduledAutomation] page response via
    {!Planning_graphql_normalize} and {!Scheduled_automation_page_graphql_j}. *)

val decode_schedule_history :
  schedule_history_query -> Yojson.Safe.t -> (schedule_history, string) result
(** Decode a GraphQL [Query.scheduledAutomation(scheduleId:)] detail response.
    The exact lookup and every returned run must belong to the selected
    schedule instance. *)

val decode_schedules_snapshot :
  Yojson.Safe.t -> (schedule_row list * string option, string) result
(** Decode a GraphQL [Query.scheduledAutomation] page response ([requests] array
    + [nextCursor]). *)

type schedule_repeat =
  | Repeat_once
  | Repeat_every of { interval_sec : int }

(** A Keeper wake the Schedule form creates. [first_due_in_sec] is a delay
    from when the server receives the request. *)
type schedule_create_request = {
  keeper_name : string;
  message : string;
  first_due_in_sec : int;
  repeat : schedule_repeat;
}

val encode_schedule_create : schedule_create_request -> Yojson.Safe.t
(** Body for [POST /api/v1/tools/masc_schedule_create]: [keeper_name],
    [message], [due_in_sec] and the recurrence ([one_shot], or [interval] with
    [recurrence_interval_sec]). *)

(** {1 Approvals & Asks Inbox} *)

type ask_mode =
  | Ask_single
  | Ask_multi

type ask_choice = {
  choice_id : string;
  label : string;
  description : string option;
}

type ask_question = {
  question_id : string;
  header : string;
  prompt : string;
  mode : ask_mode;
  allow_free_text : bool;
  free_text_hint : string option;
  choices : ask_choice list;
}

type ask_resolution =
  | Ask_open
  | Ask_answered of { answered_at : float; question_ids : string list }
  | Ask_withdrawn of { reason : string; withdrawn_at : float }

type ask_row = {
  ask_id : string;
  keeper : string;
  asked_at : float;
  context : string option;
  questions : ask_question list;
  resolution : ask_resolution;
}

type ask_response =
  | Ask_chose of string list
  | Ask_wrote of string
  | Ask_skipped

type held_tool_approval = {
  approval_id : string;
  tool_call_id : string;
  keeper : string;
  tool : string;
  args_preview : string;
  question : string;
  because : string option;
  asked_at : float;
  timeout_sec : float;
}

type tool_approval_decision =
  | Tool_approve
  | Tool_deny

type gate_pending = {
  id : string;
  keeper : string;
  tool_name : string;
  input_preview : string option;
  waiting_s : float option;
  phase : string;
}

val decode_asks_snapshot : Yojson.Safe.t -> (ask_row list, string) result
(** Decode a GraphQL [Query.keeperAsks] response via
    {!Planning_graphql_normalize} and {!Keeper_asks_graphql_j}. *)
val decode_ask_question : Yojson.Safe.t -> (ask_question, string) result
val decode_ask_resolution : Yojson.Safe.t -> (ask_resolution, string) result
val decode_ask_answers : Yojson.Safe.t -> ((string * ask_response) list, string) result
val encode_ask_response : ask_response -> Yojson.Safe.t
val decode_tool_approvals : Yojson.Safe.t -> (held_tool_approval list, string) result

val encode_ask_answer :
  keeper:string ->
  ask_id:string ->
  ?session_id:string ->
  answers:(string * ask_response) list ->
  unit ->
  Yojson.Safe.t
(** Encode [POST /api/v1/keepers/ask-answer] with server key ["name"],
    ["ask_id"], and tagged ["answers"] items. *)

val encode_tool_approval_decision :
  keeper:string ->
  tool_call_id:string ->
  approval_id:string ->
  decision:tool_approval_decision ->
  ?expected_workspace:expected_workspace ->
  unit ->
  Yojson.Safe.t
(** Encode [POST /api/v1/keepers/tool-approval] with server keys ["name"],
    ["tool_call_id"], ["approval_id"], and ["decision"] (["approve"|"deny"]). *)

type tool_approval_outcome =
  | Tool_approval_settled  (** The waiting call received the decision. *)
  | Tool_approval_remembered
      (** The wait had ended. The decision stands for the identical retried
          call. *)
  | Tool_approval_no_waiting_call
      (** No call was waiting and no matching ask was found, so the decision
          reached nothing. *)

val decode_tool_approval_outcome :
  Yojson.Safe.t -> (tool_approval_outcome, string) result
(** Decode the [{settled, remembered}] answer of
    [POST /api/v1/keepers/tool-approval]. Both true is an error. *)

val encode_gate_resolution :
  id:string -> approved:bool -> reason:string option -> Yojson.Safe.t

(** {1 Fleet Candle Ledger ([/api/v1/candle/ledger])} *)

type candle_ledger_state =
  | Ledger_present
  | Ledger_missing
  | Ledger_unavailable of string

type candle_allocation = {
  keeper : string;
  amount_milli : int;
  weight : int;
}

type candle_event_kind =
  | Candle_paid of {
      goal_id : string;
      total_milli : int;
      allocations : candle_allocation list;
    }
  | Candle_purchased of { keeper : string; item : string; amount_milli : int; equipped : bool }
  | Candle_granted of { keeper : string; amount_milli : int; reason : string }
  | Candle_gifted of {
      from_keeper : string;
      to_keeper : string;
      amount_milli : int;
      reason : string;
    }
  | Candle_gifted_item of {
      from_keeper : string;
      to_keeper : string;
      item : string;
    }
  | Candle_equipped of { keeper : string; slot : string; choice : string }
  | Candle_half_life_set of {
      mode : string;
      half_life_hours : int option;
      half_life_sec : float option;
    }
  | Candle_snapshot of {
      goal_id : string;
      title : string;
      linked_task_count : int;
    }
  | Candle_payout_owed of { goal_id : string }
  | Candle_candidates of {
      goal_id : string;
      observation : string;
      candidate_task_count : int;
      candidate_keeper_count : int;
    }
  | Candle_candidates_fenced of {
      goal_id : string;
      observation : string;
      candidate_task_count : int;
      candidate_keeper_count : int;
    }
  | Candle_window_held of { goal_id : string; task_count : int }
  | Candle_window_released of { goal_id : string }
  | Candle_unattributed of {
      goal_id : string;
      reason : string;
      observation : string;
      diagnostic_hint : string option;
    }
  | Candle_payout_failed of { goal_id : string; due_date : string }

type candle_event = {
  seq : int;
  at_unix : float;
  kind : candle_event_kind;
}

type candle_balance_row = {
  keeper : string;
  balance_milli : int;
  decayed_milli : string;
  last_event_unix : float option;
  owned_items : string list;
}

type candle_diagnostics = {
  unattributed_count : int;
  backlog_fenced_count : int;
  zero_linked_tasks_goals : int;
  held_windows_count : int;
}

type candle_ledger = {
  ledger_state : candle_ledger_state;
  total_events : int;
  balance_error : string option;
  policy_configuration : string;
  pricing_mode : string;
  disabled_reason : string option;
  half_life_sec : float option;
  issued_milli : string;
  burned_milli : string;
  circulating_milli : string;
  total_supply_milli : string;
  active_keepers : int;
  diagnostics : candle_diagnostics;
  balances : candle_balance_row list;
  recent_events : candle_event list;
}

val decode_candle_ledger : Yojson.Safe.t -> (candle_ledger, string) result

(** {1 Wave 3: Harness Health & Verification Evidence / Summary / Specs / TLC} *)

type harness_verdict_decision =
  | Harness_approve
  | Harness_reject

type harness_verdict_row = {
  timestamp : float;
  task_id : string;
  task_title : string;
  agent_name : string;
  gate : string;
  decision : harness_verdict_decision;
  reason : string;
  evaluator_runtime : string;
  fallback_reason : string option;
  notes_hash : string;
}

val harness_verdict_decision_to_string : harness_verdict_decision -> string

val format_harness_verdict : harness_verdict_decision -> string -> string
(** Render [(decision, reason)] as ["approve"], ["approve:<reason>"],
    ["reject"], or ["reject:<reason>"]. *)

val harness_verdict_label : harness_verdict_row -> string
(** [format_harness_verdict row.decision row.reason]. *)

type harness_calibration = {
  total_verdicts : int;
  approve_count : int;
  reject_count : int;
  labeled_count : int;
  false_positive_count : int;
  false_negative_count : int;
  agreement_rate : float option;
  fallback_count : int;
  distinct_runtime_count : int;
  verdicts_with_generator_runtime : int;
  distinct_runtime_rate : float option;
  recent_fallback_reasons : string list;
  unreadable_record_count : int;
}

type harness_health = {
  generated_at : float;
  scope_note : string;
  evaluator_status : string;
  fallback_ratio : float option;
  last_signal_at : float option;
  calibration : harness_calibration;
  recent_verdicts : harness_verdict_row list;
  unreadable_verdicts_count : int;
}

val is_valid_notes_hash : string -> bool
(** Strict 64-character lowercase hexadecimal validator matching server
    [POST /api/v1/dashboard/harness-label]. *)

val decode_harness_health : Yojson.Safe.t -> (harness_health, string) result

type verification_evidence_item =
  | Verif_ev_note of string
  | Verif_ev_artifact of {
      reference : string;
      content : string;
      bytes : int;
    }
  | Verif_ev_stored_body of {
      reference : string;
      bytes : int;
      sha256 : string;
    }
  | Verif_ev_binary of {
      reference : string;
      bytes : int;
      sha256 : string;
      format : string;
      body : string option;
    }
  | Verif_ev_collab of {
      reference : string;
      content : string;
      sha256 : string;
    }
  | Verif_ev_unreadable of {
      reference : string option;
      code : string;
      detail : string option;
    }

type verification_evidence_bundle = {
  task_id : string;
  verification_id : string;
  producer : string option;
  authority_kind : string;
  authority_actor : string;
  available : bool;
  unavailable_reason : string option;
  items : verification_evidence_item list;
}

type verification_unreadable = {
  unreadable_path : string;
  unreadable_detail : string;
}

type fd_observation = {
  process_exhaustion_total : int;
  system_exhaustion_total : int;
  last_exhaustion_at : float option;
  external_warn_total : int;
  external_crit_total : int;
  last_external_signal_at : float option;
  last_external_signal_reason : string option;
}

type verification_summary = {
  updated_at : string;
  total : int;
  unreadable : verification_unreadable list;
  fd_observation : fd_observation;
}

type tla_spec_entry = {
  name : string;
  path : string;
  category : string;
  has_clean_cfg : bool;
  has_buggy_cfg : bool;
  mtime_iso : string;
}

module Rocq = Wire_rocq

type external_specs =
  | External_specs of { specs_dir : string option; entries : tla_spec_entry list }
  | Invalid_external_specs

type verification_specs = {
  rocq : Rocq.t option;
  updated_at : string;
  external_specs : external_specs;
}

type tlc_result_entry = {
  spec_name : string;
  cfg_name : string;
  category : string;
  status : string;
  states_explored : int option;
  distinct_states : int option;
  diameter : int option;
  last_run_at : string option;
  violation : string option;
  log_path : string option;
}

type verification_tlc_results = {
  updated_at : string;
  results_dir : string option;
  entries : tlc_result_entry list;
}

val decode_verification_evidence :
  Yojson.Safe.t -> (verification_evidence_bundle, string) result
val decode_verification_summary :
  Yojson.Safe.t -> (verification_summary, string) result

(** Only a valid Rocq observation may survive malformed external specs.
    A legacy reply with no Rocq field still needs valid external data. *)
val decode_verification_specs :
  Yojson.Safe.t -> (verification_specs, string) result

val decode_verification_tlc_results :
  Yojson.Safe.t -> (verification_tlc_results, string) result

(** {1 Wave 4 Layer 2: HITL Gate Policy, Rules CRUD, Modes, Retry & Recovery} *)

type gate_mode =
  | Gate_manual
  | Gate_auto_judge
  | Gate_always_allow

val gate_mode_of_string : string -> gate_mode option
val gate_mode_to_string : gate_mode -> string

type gate_mode_status = {
  mode : gate_mode;
  configured : bool;
  state : string;
  read_error : string option;
}

type judge_lane_status =
  | Judge_lane_available of { lane_id : string; slots : string list }
  | Judge_lane_unavailable of { lane_id : string; reason : string }

type hitl_status = {
  gate_mode : gate_mode_status;
  external_gate_mode : gate_mode_status;
  judge_lane : judge_lane_status;
}

type gate_retry_meta = {
  id : string;
  input_hash : string;
  sequence : int;
  exact_attempt : Yojson.Safe.t;
  summary_attempt_disposition : Yojson.Safe.t;
  summary_text : string option;
  summary_judgment : string option;
}

type gate_rule = {
  id : string;
  keeper_name : string;
  tool_name : string;
  request_fingerprint : string;
  created_at : float;
  created_by : string option;
  source_approval_id : string option;
  expires_at : float option;
}

type gate_decision_kind =
  | Gate_approved
  | Gate_rejected_or_other of string

type gate_resolved_row = {
  id : string;
  event : string;
  keeper : string;
  tool : string;
  decision : string;
  decision_kind : string option;
  decision_reason : string option;
  decision_source : string option;
  authorization_source : string option;
  actor : string option;
  ts : float;
}

val classify_gate_decision : gate_resolved_row -> gate_decision_kind

type gate_snapshot = {
  generated_at : string option;
  pending : gate_pending list;
  pending_error : string option;
  retry_meta : gate_retry_meta list;
  rules : gate_rule list;
  rules_error : string option;
  recent_resolved : gate_resolved_row list;
  recent_resolved_error : string option;
  recent_resolved_partial : bool;
  hitl : hitl_status option;
}

val decode_gate_snapshot : Yojson.Safe.t -> (gate_snapshot, string) result
(** Decode a GraphQL [Query.dashboardGate] response via
    {!Planning_graphql_normalize} and {!Dashboard_gate_graphql_j}. *)

val encode_gate_resolution_with_policy :
  id:string ->
  approved:bool ->
  reason:string option ->
  remember_rule:bool ->
  ?rule_expires_at:float ->
  ?expected_workspace:expected_workspace ->
  unit ->
  Yojson.Safe.t

val encode_gate_mode : mode:gate_mode -> Yojson.Safe.t
val encode_gate_rule_delete : id:string -> Yojson.Safe.t

val encode_gate_retry :
  ?expected_workspace:expected_workspace -> gate_retry_meta -> Yojson.Safe.t

type keeper_tool_approval_mode =
  | Approval_auto
  | Approval_yolo

val keeper_tool_approval_mode_of_string :
  string -> keeper_tool_approval_mode option
val keeper_tool_approval_mode_to_string : keeper_tool_approval_mode -> string

type tool_approval_modes_snapshot = {
  overrides : (string * keeper_tool_approval_mode) list;
  default_mode : keeper_tool_approval_mode;
  restore_error : string option;
}

val decode_tool_approval_modes :
  Yojson.Safe.t -> (tool_approval_modes_snapshot, string) result

val encode_tool_approval_mode_set :
  keeper:string -> mode:keeper_tool_approval_mode -> Yojson.Safe.t

type late_approval_attempt = {
  consume_id : string;
  keeper_name : string;
  tool_name : string;
  args_fingerprint : string;
  consumed_at : float;
}

(** Why the server cannot list the attempts: a corrupt journal stays fenced
    until an operator moves it aside, an unreadable one clears when the medium
    is readable again. *)
type late_approval_journal_fault =
  | Late_journal_corrupt
  | Late_journal_unavailable

type late_approval_read =
  | Late_approval_attempts of late_approval_attempt list
  | Late_approval_journal_fault of late_approval_journal_fault

val decode_late_approval_attempts :
  Yojson.Safe.t -> (late_approval_read, string) result

val encode_hitl_ack_uncertain :
  keeper_name:string -> consume_id:string -> Yojson.Safe.t

type gate_tool_rejection_row = {
  tool : string;
  reason : string;
  count : int;
}

type gate_queue_latency_summary = {
  depth : int;
  p50_wait_sec : float option;
  p95_wait_sec : float option;
  oldest_pending_sec : float option;
}

type gate_queue_state =
  | Gate_queue_ready of gate_queue_latency_summary
  | Gate_queue_unavailable of string

type gate_tool_events_snapshot = {
  generated_at : float;
  window_minutes : int;
  tool_rejections : gate_tool_rejection_row list;
  queue : gate_queue_state;
}

val decode_gate_tool_events :
  Yojson.Safe.t -> (gate_tool_events_snapshot, string) result
