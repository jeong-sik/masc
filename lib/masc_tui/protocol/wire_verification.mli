(** Verification wire codecs: requests, verdicts, evidence, harness health, and the proofs. *)

val verification_requests_path :
  view:[ `Pending | `All ] -> limit:int -> offset:int -> string
val verification_verdict_path : string
val harness_health_path : string
val verification_evidence_path :
  task_id:string -> verification_id:string -> string
val verification_summary_path : string
val verification_rocq_path : string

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

val review_state_name : review_observation_state -> string
(** What the server calls it. *)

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
  required_artifacts : (string list, string) result;
  (** The list may have been read successfully and be empty. *)
  submitted_evidence : submitted_evidence;
  evidence_projection_error : string option;
  review_observation : review_observation option;
}

val verification_outcome : verification_request -> verification_outcome
(** Only an observed reviewer decision can pass or reject a request.
    [Verification_without_verdict] is a review that stopped before a decision
    was committed. [Verification_superseded] is not one of those: the reviewer
    reached a verdict after the Task had been closed, sent back, released or
    submitted again. *)

val other_evidence_error : verification_request -> string option
(** Aggregate warning when neither list reports an individual read error. *)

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
  view:[ `Pending | `All ] -> offset:int ->
  Yojson.Safe.t -> (verification_snapshot, string) result
(** Check the page against the requested view and offset. Only the awaiting
    view joins the backlog and reports a count of unresolved tasks. *)

val encode_verification_verdict :
  expected_workspace:Wire_common.expected_workspace ->
  task_id:string ->
  verification_id:string ->
  verdict:operator_verdict ->
  notes:string option ->
  Yojson.Safe.t
(** Encode strict allowlist request body for [POST /api/v1/verification/verdict]. *)

val decode_verification_verdict :
  expected_workspace:Wire_common.expected_workspace ->
  task_id:string -> verification_id:string -> verdict:operator_verdict ->
  Yojson.Safe.t -> (unit, string) result
(** The accepted verdict must belong to the workspace and submission the operator reviewed. *)

(** {1 Harness health and verification evidence} *)

type harness_verdict_decision =
  | Harness_approve
  | Harness_reject

type harness_verdict_row = {
  timestamp : float;
  task_id : string;
  task_title : string;
  agent_name : string;
  decision : harness_verdict_decision;
  reason : string;
  evaluator_runtime : string;
  notes_hash : string;
  review_request_id : string option;
  (** Only verdicts on a recorded review identify a verification request. *)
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
  distinct_runtime_count : int;
  verdicts_with_generator_runtime : int;
  distinct_runtime_rate : float option;
  unreadable_record_count : int;
}

type harness_health = {
  generated_at : float;
  scope_note : string;
  last_signal_at : float option;
  calibration : harness_calibration;
  recent_verdicts : harness_verdict_row list;
  unreadable_verdicts_count : int;
}

val is_valid_notes_hash : string -> bool
(** Strict 64-character lowercase hexadecimal validator matching server
    [POST /api/v1/dashboard/harness-label]. *)

type harness_correction = Correction_recorded | Correction_follow_up_unconfirmed

val decode_harness_correction :
  notes_hash:string -> verdict:harness_verdict_decision ->
  Yojson.Safe.t -> (harness_correction, string) result
(** The terminal never requests sharing a submission excerpt. *)

type latest_label =
  | Submission_outside_window
  | No_readable_label
  | Operator_label of {
      decision : harness_verdict_decision;
      shares_note : bool;
      at : float;
    }

type correction_history = { latest : latest_label; unreadable : int }

val harness_correction_path : string

val decode_latest_harness_judgment :
  notes_hash:string -> Yojson.Safe.t -> (correction_history, string) result
(** Read the most recent operator label for the submitted hash. A match
    cannot establish whether a particular POST reached the journal. *)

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
  | Verif_ev_check of {
      reference : string;
      run : string;  (** The run's record at submission, JSON text. *)
      files : string;
          (** How the submitted files compare with the ones the run saw, in
              words: the same, the same with files the run did not see,
              different, or not compared. *)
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

module Rocq = Wire_rocq

type verification_rocq = {
  rocq : Rocq.t;
  updated_at : string;
}

val decode_verification_evidence :
  Yojson.Safe.t -> (verification_evidence_bundle, string) result
val decode_verification_summary :
  Yojson.Safe.t -> (verification_summary, string) result

(** Require a complete, unambiguous observation, including its timestamp. *)
val decode_verification_rocq :
  Yojson.Safe.t -> (verification_rocq, string) result
