(** The registry of Goal–Task links: which Tasks each Goal holds, and which
    Goals each Task belongs to. A Task record names no Goal; this file is the
    only place the link is written.

    All readers treat the registry as empty when both files are absent.
    If the primary is missing but a recovery snapshot exists, every reader
    returns [Error]. *)

type goal_task_links_write_error = string

type link_goalless_task_to_goal_error =
  | Already_linked_to_goals of string list
  | Link_write_failed of goal_task_links_write_error

module Task_id_map : Map.S with type key = string

(** The lossy key used by the historical Goal–Task link registry. Equal keys
    do not establish that the original Goal or Task IDs were equal. *)
val normalize_link_id : string -> string

(** Path to the persistent goal-task link registry. *)
val goal_task_links_path : Workspace_utils_backend_setup.config -> string

(** {1 For showing links}

    An I/O error or invalid JSON in the primary permits a read from the
    recovery snapshot, with a warning. If that snapshot cannot supply the
    links, the result is [Error]. Valid JSON with an invalid registry shape
    in the primary always returns [Error]. *)

(** Each Goal with its Tasks. *)
val read_goal_task_links_r :
  Workspace_utils_backend_setup.config ->
  ((string * string list) list, string) result

(** Each Task with its Goals, for {!goals_for_task}. *)
val read_task_goal_map_r :
  Workspace_utils_backend_setup.config ->
  (string list Task_id_map.t, string) result

(** {1 For acting on links}

    These two readers return normalized links from the primary alone.
    An unreadable or malformed primary returns [Error] even when a recovery
    snapshot is available. Use {!task_goals_authoritative_r} or
    {!task_membership_for_goal_r} when the exact identities matter. *)

val read_goal_task_links_authoritative_r :
  Workspace_utils_backend_setup.config ->
  ((string * string list) list, string) result

val read_task_goal_map_authoritative_r :
  Workspace_utils_backend_setup.config ->
  (string list Task_id_map.t, string) result

(** The Goals of one Task, ordered by Goal id. [[]] means the Task is linked to
    none. *)
val goals_for_task : string list Task_id_map.t -> task_id:string -> string list

(** Task identities reserved by the primary registry, even when a
    corresponding Task is no longer in the backlog. Padded keys still
    reserve their normalized ids. Duplicate fields can hide identities
    and refuse allocation. *)
val highest_linked_number_r : Workspace_utils.config -> (int, string) result

val task_goals_authoritative_r :
  Workspace_utils_backend_setup.config -> task_id:string -> (string list, string) result
(** Exact Goal identifiers from the primary registry. Ambiguous or padded
    identities cannot establish a routing address. *)

val task_membership_for_goal_r :
  Workspace_utils.config -> goal_id:string -> (string list * string list, string) result
(** Task IDs currently linked exclusively to this Goal and those shared with
    other Goals, from one primary registry observation. Refuses ambiguous
    normalized identities. Membership is independent of Task lifecycle. *)

(** {1 Changing links} *)

(** Persist the whole registry. The caller holds the links lock. *)
val write_goal_task_links_result :
  ?rollback_on_recovery_failure:bool ->
  ?previous_links:(string * string list) list ->
  Workspace_utils_backend_setup.config ->
  (string * string list) list ->
  (unit, goal_task_links_write_error) result

val prune_links_for_goal_result :
  Workspace_utils_backend_setup.config ->
  goal_id:string ->
  (unit, goal_task_links_write_error) result
(** Under the caller's Goal lock, take the backlog then the links lock.
    Freeze affected pending Task inputs before pruning their original links.
    A backlog failure leaves the link registry intact. *)

(** Remove one Task from every Goal under the links lock. Callers deleting
    Tasks hold the backlog lock through this operation. Primary-only mutation;
    missing references are a no-op. *)
val prune_links_for_task_result :
  Workspace_utils.config -> task_id:string -> (unit, string) result

(** Add one task-to-goal link when [task_id] has no existing goal link, or
    return [Ok ()] idempotently without rewriting the registry when
    [task_id]'s sole existing link is already [goal_id].
    The read/check/write sequence runs under the goal-task-links file lock.
    Returns [Error (Already_linked_to_goals existing_goal_ids)] when the task
    is linked to another goal or multiple goals, and
    [Error (Link_write_failed msg)] when the registry could not be durably
    written and verified. *)
val link_goalless_task_to_goal :
  Workspace_utils_backend_setup.config ->
  goal_id:string ->
  task_id:string ->
  (unit, link_goalless_task_to_goal_error) result

(** Commit a single or batch creation. The caller holds the backlog
    lease, the Goal lease for validated links, and protects settlement
    against cancellation. A refused lease leaves both stores untouched.
    A failed backlog primary restores the previous registry under the
    same index lease, reporting any failure to restore. *)
val commit_creation :
  ?after_primary_commit:(unit -> unit) ->
  Workspace_utils.config ->
  Masc_domain.backlog ->
  (string * string option) list ->
  (Workspace_backlog.write_backlog_outcome, [ `Link of string | `Backlog of string ]) result

module For_testing : sig
  (** Run a function when {!commit_creation} is about to restore the previous
      registry, so a test can make the restoring fail. *)
  val with_before_link_rollback : (unit -> unit) -> (unit -> 'a) -> 'a
end
