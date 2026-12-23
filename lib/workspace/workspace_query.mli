(** Workspace_query -- Task/agent/message query and listing functions.

    Workspace operations include priority changes, raw list retrieval, orphan
    auditing, message collection, agent-session-bound checks, and formatted
    listing.

    Inherits types and helpers from {!Workspace_utils} and {!Workspace_state}. *)

open! Workspace_utils

(** {1 Task Priority} *)

type update_priority_outcome =
  | Updated of
      { task_id : string
      ; old_priority : int
      ; new_priority : int
      }
  | Not_found of { task_id : string }

type update_priority_error =
  | Not_initialized
  | Invalid_priority_target of Masc_domain.masc_error
  | Backlog_read_error of string
  | Backlog_write_error of string
  | Lock_error of Masc_domain.masc_error
  | Unexpected_error of string

(** Update a task's priority without collapsing storage or lock failures into a
    successful string response. *)
val update_priority :
  config ->
  task_id:string ->
  priority:int ->
  (update_priority_outcome, update_priority_error) result

(** {1 Raw Data Retrieval} *)

type task_creation_lookup =
  | Creation_unobserved
  | Creation_recorded of string
  | Creation_ambiguous of string list

type task_creation_reading = {
  creation_backlog_version : int;
  creation_lookup : task_creation_lookup;
}

val read_task_creation_r :
  config -> request_id:Masc_domain.task_creation_request_id ->
  (task_creation_reading, string) result
(** Read original creation facts from the strict primary backlog. No recovery
    fallback, title inference, mutation or replay. Unobserved is not proof of
    non-creation (a request may be in flight or never correlated); recorded is
    creation evidence, not current existence/status/completion. Duplicate
    request IDs are ambiguous, including after Task archival or deletion. *)

type task_status_location = Task_backlog | Task_archive

type task_inspection =
  | Inspected_task of { task : Masc_domain.task; location : task_status_location }
  | Task_unobserved
  | Task_deletion_recorded of Masc_domain.task_deletion_receipt

val read_task_inspection_r :
  config -> task_id:string -> (task_inspection, string) result
(** Strict primary, then exact archive, then primary recheck to cover restore.
    Retained deletion evidence is reported only after both stores have no
    observed Task. No fallback, repair or mutation. These are observations,
    not an atomic cross-store snapshot or completion verdict. *)

type task_status_reading = {
  location : task_status_location;
  status : Masc_domain.task_status;
}

val read_task_status_r :
  config -> task_id:string -> (task_status_reading option, string) result
(** Read the exact Task from the strict primary backlog, then the archive when
    needed. Never replace an unreadable primary with a recovery copy or infer a
    Task from an agent's current-task cache. A missing archive result rechecks
    the backlog to cover restoration. [None] is an unobserved lookup, not proof
    of deletion; the two stores are not one atomic snapshot. No mutation. *)

(** Return raw task list (used by orchestrator).
    Requires initialization. *)
val get_tasks_raw : config -> Masc_domain.task list

(** Like {!get_tasks_raw} but returns [[]] when not initialized. *)
val get_tasks_safe : config -> Masc_domain.task list

(** A rejection nobody has answered. The backlog keeps a rejection from the
    verdict until its Task is submitted again, completed, cancelled, deleted
    or put back to Todo (released by its holder, by an operator, or by the
    authority when the producer has no queue): first as one still to be
    delivered, then as one written to the producer's Keeper queue. A
    delivered rejection says the queue holds it, not that the producer read
    it. *)
type unanswered_rejection =
  | Rejection_awaiting_delivery of Masc_domain.pending_completion_rejection
  | Rejection_delivered of Masc_domain.pending_completion_rejection

(** The rejection either way: its Task, verification, authority and when it
    was committed. *)
val rejection_of_unanswered :
  unanswered_rejection -> Masc_domain.pending_completion_rejection

(** The tasks of {!get_tasks_safe} and, from the same backlog read, every
    rejection that is still unanswered. One read, so a Task and its rejection
    are of the same backlog version. Both are empty when not initialized. *)
val get_tasks_with_unanswered_rejections_safe :
  config -> Masc_domain.task list * unanswered_rejection list

(** Return all agents including inactive (for orchestrator).
    Requires initialization. *)
val get_agents_raw : config -> Masc_domain.agent list

(** Return active agents only.  Returns [[]] when MASC is not
    initialized — safe for dashboard and display contexts. *)
val get_active_agents : config -> Masc_domain.agent list

(** Which of the three merged sources a roster row came from. *)
type agent_source =
  | Agent_record  (** A record under the agents directory. *)
  | Workspace_state
      (** A name in the workspace state's active list. Its two time fields
          hold the workspace's start time. *)
  | Keeper_registry
      (** A Keeper of the live registry. Its [session_bound_at] and
          [last_seen] are the time of the read, not facts about the Keeper. *)

val recorded_agent : Masc_domain.agent * agent_source -> Masc_domain.agent option
(** Only an agent record supplies its own session and last-seen timestamps.
    A row derived from membership or the runtime registry has a name, but
    its synthetic times do not establish liveness. *)

val get_active_agent_sources_observed :
  config -> (Masc_domain.agent * agent_source) list * string list
(** {!get_active_agents_observed} with each row's source beside it; the first
    source to name an agent keeps the row. Failure messages for this public
    projection summarize the affected sources without paths or exception text. *)

val get_active_agents_observed :
  ?known_state:Masc_domain.workspace_state -> config -> Masc_domain.agent list * string list
(** The roster together with the reads that failed while building it. The
    roster is merged from three sources, so one can fail while the others
    answer and the shorter list that results says nothing about it. A caller
    that shows the roster to a person should use this and report what is
    missing; {!get_active_agents} keeps the plain list for callers that only
    consume the names. A caller already reporting its own state observation
    can pass [known_state] to reuse that membership without a second read. *)

(** Like {!get_agents_raw} but returns [[]] when not initialized
    instead of raising.  Includes inactive agents.
    Useful for keeper backlog-triage enrollment. *)
val get_all_agents : config -> Masc_domain.agent list

(** Find owned tasks ([Claimed], [InProgress], [AwaitingVerification]) whose
    exact assignee identity is absent from explicit active workspace/session
    membership. [last_seen] is observational only. Returns [(task, assignee)]
    pairs for orphaned tasks. *)
val audit_orphan_tasks : config -> (Masc_domain.task * string) list

val audit_orphan_tasks_in_tasks
  :  config
  -> Masc_domain.task list
  -> (Masc_domain.task * string) list
(** Apply the orphan audit to an already-read backlog task snapshot. This keeps
    callers that project several backlog fields on one authoritative revision
    from triggering a second backlog read. *)

(** Typed source of truth for orphan-status classification.
    [Some label] for an orphan-eligible status (Claimed / InProgress /
    AwaitingVerification), [None] otherwise. Exhaustive over [task_status] so a
    new constructor is a compile error here rather than a silent gauge drop. *)
val orphan_status_class_of_status :
  Masc_domain.task_status -> Masc_domain.Task_status_tag.t option

(** The fixed set of orphan status classes (claimed /
    in_progress / awaiting_verification) — exactly the [Some]-range of
    {!orphan_status_class_of_status}. The orphan gauge reports every class
    so a cleared class resets to 0 instead of going stale. *)
val orphan_status_classes : Masc_domain.Task_status_tag.t list

(** Count orphan-audit results per status class over
    {!orphan_status_classes}. Pure (no I/O); the metric emitter is the
    single-owner orchestrator pulse. Always returns one entry per class. *)
val orphan_counts_by_status_class
  :  (Masc_domain.task * string) list
  -> (Masc_domain.Task_status_tag.t * int) list

(** {1 Agent Membership} *)

(** Check if an agent has an active session the current workspace. *)
val is_agent_session_bound : config -> agent_name:string -> bool

(** {1 Messages} *)

(** A post has a producer-recorded external, operator or Keeper origin.
    An automatic task cache correction can retain that origin. Corrections
    and rows with no recorded origin remain available in the full log. *)
val is_posted_message : Masc_domain.message -> bool

type workspace_overview =
  | Workspace_absent of string list
  | Workspace_observed of
      { agent_sources : (Masc_domain.agent * agent_source) list
      ; roster_failures : string list
      ; backlog : (Workspace_backlog.backlog_observation, string) result
      ; recent_messages : Masc_domain.message list
      }

val observe_overview : ?message_limit:int -> config -> workspace_overview
(** Read a roster and backlog using one observation of membership, also
    reading messages when [message_limit] is positive. An absent workspace
    may carry a membership read error. This is a read-only view, not a
    transaction across files. *)

(** Return raw messages since [since_seq], up to [limit]. *)
val get_messages_raw :
  config -> since_seq:int -> limit:int -> Masc_domain.message list

(** Return the newest [limit] messages for which [keep] holds, newest first.

    [limit] counts MATCHES, not messages read. A caller that filters after
    calling {!get_messages_raw} cannot say that: the store fills the window with
    every agent's messages and the caller's filter thins it to whatever is left,
    reaching zero once other agents are busier. Each such call site compensated
    with its own multiplier, and every multiplier is wrong at some fleet size. *)
val get_messages_matching :
  config ->
  since_seq:int ->
  limit:int ->
  keep:(Masc_domain.message -> bool) ->
  Masc_domain.message list

(** Return all raw messages after [since_seq], ordered
    from oldest unseen to newest unseen. *)
val get_all_messages_raw :
  config -> since_seq:int -> Masc_domain.message list

(** {1 Formatted Output} *)

(** List tasks with optional filters, returning a formatted string. *)
val list_tasks :
  ?include_done:bool -> ?include_cancelled:bool ->
  ?status:Masc_domain.Task_status_tag.t -> config -> string
(** AwaitingVerification tasks expose request metadata only. Submitted evidence
    is available through the authenticated completion-authority boundary. *)

(** Format messages with their durable sequence numbers. With [posted_only],
    only {!is_posted_message} rows count towards [limit]. [since_seq = None]
    selects the newest window, newest first. [Some seq] starts at the oldest
    message after [seq] so the final displayed sequence can resume the read. *)
val get_messages : ?posted_only:bool -> config -> since_seq:int option -> limit:int -> string

(** {1 Filename Validation} *)

(** Check if a filename contains only safe characters
    (alphanumeric, underscore, hyphen, dot). *)
val is_valid_filename : string -> bool

(** {1 Message Directory Cache} *)

(** Clear the in-process settled-stat message directory listing cache. *)
val clear_message_dir_cache : unit -> unit

(** Test-only: cumulative yields performed by the metered loops that build
    sorted message directory entries. A test reads it before and after one
    scan and takes the difference as that scan's own yield count, so the
    assertion does not depend on elapsed time or a rival fiber's turns. *)
val build_sorted_yield_count_for_testing : unit -> int

(** Return [(hits, misses, cached_dir_count)] for the settled-stat message
    directory listing cache. *)
val message_dir_cache_stats : unit -> int * int * int

(** Pure newest-first filename selection helper (exposed for parity testing
    against the settled-stat directory cache). *)
val select_recent_message_names :
  since_seq:int -> limit:int -> string list -> string list

(** {1 Internal Helpers (used by sibling workspace modules)} *)

(** How far back a message read walks. [Newest_window] stops at [limit] names
    because each one is an answer; [Matching] keeps walking until [limit]
    messages satisfy the predicate. *)
type message_scan =
  | Newest_window
  | Matching of (Masc_domain.message -> bool)

