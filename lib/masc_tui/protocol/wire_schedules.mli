(** Schedule wire codecs: the page, one schedule's history, and creation. *)

val schedules_path : ?cursor:string -> unit -> string
(** [GET /graphql] path of [Query.scheduledAutomation(activeOnly: true, cursor:)]. *)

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

(* Why the runner left a due run unsent: the server's Schedule_runner.hold_reason.
   The last three say what a Lane action that has not started waits for. *)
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

type schedule_repeat = Schedule_recurrence.recurrence =
  | One_shot
  | Interval of { interval_sec : int }
  | Daily of { hour : int; minute : int; second : int; timezone : string }
  | Cron of { expression : string; timezone : string }

type local_date

val local_date : string -> local_date option
(** Keep the validated [YYYY-MM-DD] text for the server to interpret
    in the schedule's time zone. *)

type schedule_start =
  | Next_occurrence
  | After_seconds of int
  | From_date of local_date

val fresh_schedule_id : unit -> string

type schedule_create_request = private {
  schedule_id : string;
  keeper_name : string;
  message : string;
  first_run : schedule_start;
  repeat : schedule_repeat;
}

val make_schedule_create :
  schedule_id:string ->
  keeper_name:string ->
  message:string ->
  first_run:schedule_start ->
  repeat:schedule_repeat ->
  (schedule_create_request, Masc_tui_core.Say.t) result
(** An explicit delay starts at dispatch. Daily and cron can also use the
    next matching time, optionally starting on a given local date. *)

val encode_schedule_create : schedule_create_request -> Yojson.Safe.t
(** Body for [POST /api/v1/tools/masc_schedule_create]. *)

type first_due_check = Checked | Calendar_unverified of string

type schedule_receipt = private {
  created_instance : string;
  first_due : first_due_check;
}

val decode_schedule_create :
  schedule_create_request -> Yojson.Safe.t -> (schedule_receipt, string) result
(** Check the creation against the submitted id, Keeper, message, rule and
    first run. A regional clock can differ on the two hosts. A repeat submission
    with an unverified time must preserve the operator's draft. *)

type schedule_outcome =
  | Registered of schedule_receipt
  | Already_registered
  | Review_existing
  | Id_reserved

val decode_schedule_conflict :
  schedule_create_request -> Yojson.Safe.t -> (schedule_outcome, string) result
(** A typed duplicate refusal cannot confirm a new creation. Compare a
    readable earlier registration with the current draft before closing. *)

val sched_nonblank : field:string -> string -> (string, string) result

val sched_opt_nonblank : string option -> string option

val sched_finite_float : field:string -> float -> (float, string) result
