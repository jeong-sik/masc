(** Goal wire codecs: goals, their measure, and their transitions. *)

open Masc_tui_core

val goal_confirmation_path : string
val goal_confirmation_get_path : goal_id:string -> string

(** {1 Goals (Strict [goal_phase], Legacy [status] Forbidden)} *)

type goal_resumable = Goal_phase_laws.resumable =
  | Resume_executing
  | Resume_verifying
  | Resume_awaiting_confirmation

type goal_phase = Goal_phase_laws.phase =
  | Executing
  | Verifying
  | Awaiting_confirmation
  | Completed
  | Dropped
  | Paused of goal_resumable
  | Blocked of goal_resumable

type goal_action = Goal_phase_laws.Public_action.t =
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

(** What the verification ledger says against the criterion the Goal has now. *)
type goal_proof_refusal =
  | Proof_not_refused
      (** No verdict yet, a passing one, or one on an earlier criterion. *)
  | Proof_refused of string  (** The verifier's reason. *)
  | Proof_unreadable of string
      (** The ledger could not be read, or its refusal names no reason. *)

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
  proof_refusal : goal_proof_refusal;
  created_at : string option;
  updated_at : string option;
  linked_task_count : int Observed.t;
}

val review_text : goal -> string option
(** The one review line of a Goal card: the last transition's note, else what
    {!goal_proof_refusal} says. What draws the line and what counts its rows
    both read it here. *)

type goal_confirmation_request = {
  goal_id : string;
  criterion_revision : string;
  request_id : string;
  verification_run_id : string;
  expected_workspace : Wire_common.expected_workspace;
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
  expected_workspace:Wire_common.expected_workspace ->
  Yojson.Safe.t
(** Body for [POST /api/v1/tools/masc_goal_transition]. The route refuses a
    transition whose body does not name the workspace the operator saw. *)

val encode_goal_confirmation : goal_confirmation_request -> Yojson.Safe.t
(** Encode strict allowlist request body for [POST /api/v1/goals/confirmation]. *)

val decode_goal_confirmation :
  Yojson.Safe.t -> (goal_confirmation_proof, string) result
(** Decode [GET /api/v1/goals/confirmation] proof fields for modal prefill. *)

val parse_goal_measure_input :
  kind:string -> spec:string -> (Goal_measure.t, string) result
(** Parse operator modal fields into a closed {!Goal_measure.t} matching
    [config/tools/masc_goal_upsert.toml] ([done_when], [count], [quantity]). *)

val encode_goal_upsert :
  ?id:string ->
  title:string ->
  ?measure:Goal_measure.t ->
  procedure:string ->
  ?priority:int ->
  ?due_date:string ->
  ?expected_workspace:Wire_common.expected_workspace ->
  unit ->
  Yojson.Safe.t
(** Arguments object for MCP [masc_goal_upsert]. Strictly omits [status] and
    [phase], because the tool's declaration refuses keys it does not name. *)

type mcp_tool_ack = Accepted | Refused of string

val decode_mcp_tool_call_ack : Yojson.Safe.t -> (mcp_tool_ack, string) result
(** Distinguish a tool or JSON-RPC refusal from a malformed reply. *)

val nonblank_opt : string option -> string option

val map_graphql_goal : Planning_graphql_t.goal -> (goal, string) result

val string_of_unavailable_reason : Planning_graphql_t.goal_unavailable_reason_kind -> string

val string_of_mirror_status : Planning_graphql_t.goal_mirror_status_kind -> string

val string_of_reset_step : Planning_graphql_t.goal_reset_step_kind -> string
