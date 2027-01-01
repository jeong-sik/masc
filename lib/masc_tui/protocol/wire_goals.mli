(** Goal wire codecs: goals, their measure, and their transitions. *)


(** {1 Goals (Strict [goal_phase], Legacy [status] Forbidden)} *)

type goal_resumable = Goal_phase.resumable =
  | Resume_executing
  | Resume_verifying
  | Resume_awaiting_confirmation

type goal_phase = Goal_phase.t =
  | Executing
  | Verifying
  | Awaiting_confirmation
  | Completed
  | Dropped
  | Paused of goal_resumable
  | Blocked of goal_resumable

type goal_action = Goal_phase.Public_action.t =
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

(** A historical request still identifies the ledger row for the next
    write. Only a verdict on the current criterion supplies a refusal. *)
type goal_proof =
  | Proof_idle
  | Proof_observed of { request_id : string; refusal : string option }
  | Proof_unreadable of string

(** Only a report for the current criterion supplies a value. Neither a
    missing record nor a failed read implies anything about completion. *)
type goal_measurement =
  | Measurement_not_recorded
  | Measurement_reported of {
      observed_value : string;
      evidence : string;
      actor : string;
      recorded_at : string;
    }
  | Measurement_unavailable of string
  | Measurement_criterion_mismatch

type goal = {
  id : string;
  node_id : string;  (** GraphQL [Goal.id]; [id] is [Goal.goalId]. *)
  title : string;
  phase : goal_phase;
  priority : int;
  due_date : string option;
  measure : string;
  measurement : goal_measurement;
  procedure : string;
  criterion_revision : string option;
  criterion_verdict : goal_criterion_verdict;
  last_review_note : string option;
  last_review_at : string option;
  proof : goal_proof;
  created_at : string option;
  updated_at : string option;
}

val review_text : goal -> string option
(** The one review line of a Goal card: the last transition's note, else what
    {!goal_proof} says. What draws the line and what counts its rows
    both read it here. *)

val goal_phase_to_string : goal_phase -> string

val parse_goal_measure_input :
  kind:string -> spec:string -> (Goal_measure.t, string) result
(** Parse operator modal fields into a closed {!Goal_measure.t} matching
    [config/tools/masc_goal_upsert.toml] ([done_when], [count], [quantity]). *)

type due_date_change = Keep_due_date | Clear_due_date | Set_due_date of string
(** What a save does to the stored due date. The tool keeps the date when the
    field is absent and removes it when the field is null. *)

val encode_goal_upsert :
  ?id:string ->
  title:string ->
  ?measure:Goal_measure.t ->
  procedure:string ->
  ?priority:int ->
  ?due_date:due_date_change ->
  expected_workspace:Wire_common.expected_workspace ->
  unit ->
  Yojson.Safe.t
(** Arguments object for MCP [masc_goal_upsert]. Strictly omits [status] and
    [phase], because the tool's declaration refuses keys it does not name. *)

val map_graphql_goal : Planning_graphql_t.goal -> (goal, string) result

val string_of_unavailable_reason : Planning_graphql_t.goal_unavailable_reason_kind -> string

val string_of_mirror_status : Planning_graphql_t.goal_mirror_status_kind -> string

val string_of_reset_step : Planning_graphql_t.goal_reset_step_kind -> string
