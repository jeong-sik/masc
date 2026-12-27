(** Execution Memory (Run) — track task runs in [.masc/runs/{task_id}].

    Synchronous filesystem operations, except that {!list} waits for its
    pool job. Per task, the following files live under the run directory:

    - [run.json] — current committed plan and metadata
    - [revisions/<number>.json] — individual earlier records
    - [plan.md] — a local copy which can differ after a failed write *)

(** {1 Types} *)

type run_record = private {
  task_id : string;
  agent_name : string option;
  plan : string;
  previous_revision : int option;
  created_at : string;
  updated_at : string;
}

type error =
  | Invalid_text of string
  | Missing_run of { task_id : string; path : string }
  | Missing_revision of { task_id : string; revision : int }
  | Invalid_run of { task_id : string; path : string }
  | Unreadable_run of string
  | Publication_refused of Workspace_utils.lease_commit_refusal
  | Storage_failure of string

val error_to_string : error -> string

(** {1 Tool responses} *)

val revision : run_record -> int
(** Zero for the initial record. Every committed update advances by one. *)

val run_record_to_json : run_record -> Yojson.Safe.t

type run_listing

(** [count] counts readable runs. [shown] counts the [runs] returned, each
    with [plan_bytes] in place of its body. [unreadable_count] counts
    failures, with [unreadable_task_ids] in task ID order. *)
val run_listing_to_json : run_listing -> Yojson.Safe.t

(** {1 Path builders} *)

val run_json_path : Workspace_utils.config -> string -> string

(** {1 Run lifecycle}

    [init], [update_plan] and the creation inside [get] write [run.json]
    under one per-[run.json] file lock, so concurrent fibers do not lose
    one another's writes. *)

val read_run :
  Workspace_utils.config -> Validation.Task_id.t -> (run_record, error) result

(** [init config ~task_id ~agent_name] starts a blank plan.
    An existing plan remains addressable at its previous number. *)
val init :
  Workspace_utils.config ->
  task_id:Validation.Task_id.t ->
  agent_name:string option ->
  (run_record, error) result

(** [revise] receives the locked current record. If another writer takes
    over an expired lease, this write returns [Publication_refused] before
    touching either the archive or the plan. [Missing_run] requires init. *)
val update_plan :
  Workspace_utils.config ->
  task_id:Validation.Task_id.t ->
  revise:(run_record -> string) ->
  (run_record, error) result

(** {1 Queries} *)

val read_revision :
  Workspace_utils.config ->
  task_id:Validation.Task_id.t ->
  revision:int ->
  (run_record, error) result
(** Read the specified commit of this task without initializing a run.
    Like [read_run], this never writes a file. *)

(** Bundle {!run_record} + plan text into a single JSON object.
    Omit [revision] to read or create the current run. An explicit
    [revision] reads only that snapshot and never initializes the task. *)
val get :
  ?agent_name:string ->
  ?revision:int ->
  Workspace_utils.config ->
  task_id:Validation.Task_id.t ->
  (Yojson.Safe.t, error) result

(** Newest readable runs first. A timestamp that does not parse sorts last.
    [limit] applies separately to the readable runs and the unreadable IDs.
    Failure to enumerate the store returns an error. *)
val list : Workspace_utils.config -> limit:int -> (run_listing, error) result

val runs_dirname : string
(** The directory runs sit in below [<base>/.masc]. *)
