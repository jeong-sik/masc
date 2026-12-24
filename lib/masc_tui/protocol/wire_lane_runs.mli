(** Exact lane run wire codecs: the runs, their status, and one run in detail. *)

val exact_lane_run_detail_path : run_id:string -> string
(** [GET /graphql] path of [Query.laneRun(runId: $run_id)]. *)

val exact_lane_runs_path : limit:int -> string

(** [Query.laneRuns] merges three registries. Each names
    its statuses with its own [status_label]: [Exact_lane_run_registry],
    [Verification_run_registry] and [Goal_verification_run_registry]. *)
type exact_output_status =
  | Exact_running
  | Exact_succeeded
  | Exact_cancelled
  | Exact_failed of { code : string; detail : string }
  | Exact_completion_persistence_failed
  | Exact_completion_durability_unknown

type task_review_status =
  | Task_review_running
  | Task_review_approved
  | Task_review_rejected
  | Task_review_infrastructure_unavailable
  | Task_review_not_reviewed
  | Task_review_commit_failed
  | Task_review_execution_pending
  | Task_review_execution_repair_required
  | Task_review_raised
  | Task_review_cancelled
  | Task_review_superseded

type goal_review_status =
  | Goal_review_running
  | Goal_review_reviewed
  | Goal_review_committed
  | Goal_review_superseded
  | Goal_review_deferred
  | Goal_review_raised
  | Goal_review_cancelled

type lane_run_status =
  | Exact_output of exact_output_status
  | Task_verification of task_review_status
  | Goal_verification of goal_review_status

type exact_lane_run = {
  run_id : string;
  lane : string;
  subject_id : string option;
      (** The reviewed task or goal id; [None] for an exact-output run. *)
  status : lane_run_status;
  started_at_unix : float;
}

val decode_exact_lane_runs : Yojson.Safe.t -> (exact_lane_run list, string) result

type exact_lane_run_detail = {
  run_id : string;
  run_kind : string;
  lane : string;
  subject_id : string option;
  actor : string option;
  status : string;
  started_at : float option;
  elapsed_s : float option;
  selected_slot : string option;
  skill_evidence_state : string option;
  input_json : Yojson.Safe.t option;
  output_json : Yojson.Safe.t option;
  raw_json : Yojson.Safe.t;
}

type exact_lane_run_detail_read =
  | Lane_run_detail_found of exact_lane_run_detail
  | Lane_run_detail_not_found of { run_id : string }
  | Lane_run_detail_ambiguous of { run_id : string; reason : string }
  | Lane_run_detail_changed of { run_id : string }

val decode_exact_lane_run_detail_read :
  Yojson.Safe.t -> (exact_lane_run_detail_read, string) result
(** A snapshot changed while reading the payload needs a new read.
    Missing and ambiguous run IDs retain their separate outcomes. *)

val decode_exact_lane_run_detail :
  Yojson.Safe.t -> (exact_lane_run_detail, string) result
