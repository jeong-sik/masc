(** Gate wire codecs: modes, rules, pending and resolved calls, late approvals, tool events. *)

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

type decision_route = Dashboard_gate | Keeper_review

val decision_path : decision_route -> string

type gate_pending = {
  id : string;
  decision_route : decision_route option;
  (** [None] means the viewer may read this request but cannot decide it. *)
  keeper : string;
  tool_name : string;
  (** The tool the request asks to run, also when a review holds its call. *)
  input_json : string;
  (** The whole input of the call, with its secret values masked by the server. *)
  waiting_s : float option;
  phase : string;
}

val encode_gate_resolution :
  id:string -> approved:bool -> reason:string option -> Yojson.Safe.t

type rule_result =
  | No_rule_requested
  | Rule_confirmed of string
  | Rule_unconfirmed

type audit_result =
  | No_audit_issue
  | Audit_unconfirmed
  | Audit_write_failed
  | Audit_cleanup_failed

val audit_receipt : Yojson.Safe.t -> audit_result

type resolution = { rule : rule_result; audit : audit_result }

val decode_resolution :
  id:string -> approved:bool -> remember_rule:bool -> rule_expires_at:float option ->
  Yojson.Safe.t -> (resolution, string) result
(** Check the decision independently of the optional rule and audit appends.
    An unconfirmed side effect must not cause a second decision. *)

(** {1 Gate policy, rules, modes, retry and recovery} *)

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

(** What the auto judge advises for a waiting call. *)
type gate_judgment =
  | Judged_approve
  | Judged_deny
  | Judged_require_human

(** Where the auto judge stands with a waiting call. In the manual mode it is
    asked about none of them, so [Summary_not_requested] stays until a person
    decides. *)
type gate_summary =
  | Summary_not_requested
  | Summary_pending
  | Summary_failed of string option
  | Summary_available of { judgment : gate_judgment; text : string option }

type gate_retry_meta = {
  id : string;
  input_hash : string;
  sequence : int;
  exact_attempt : Yojson.Safe.t;
  summary_attempt_disposition : Yojson.Safe.t;
  summary : gate_summary;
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
  | Gate_rejected

type gate_resolved_row = {
  id : string;
  event : string;
  keeper : string;
  tool : string;  (** As [tool_name] of {!gate_pending}. *)
  decision : string;
  decision_kind : gate_decision_kind;
  decision_reason : string option;
  decision_source : string option;
  actor : string option;
  ts : float;
}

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
  ?expected_workspace:Wire_common.expected_workspace ->
  unit ->
  Yojson.Safe.t

val encode_gate_mode : mode:gate_mode -> Yojson.Safe.t
val encode_gate_rule_delete : id:string -> Yojson.Safe.t

val encode_gate_retry :
  ?expected_workspace:Wire_common.expected_workspace -> gate_retry_meta -> Yojson.Safe.t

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
