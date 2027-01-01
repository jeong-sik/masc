(** Goal_store — shared planning goals with a dedicated lifecycle phase.

    Persists goals under [<base>/.masc/goals.json] with an integer [version]
    counter and an ISO-8601 [updated_at] stamp, and attempts to update
    [goals.json.last-good] after every committed write. Each goal carries a
    {!Goal_phase.t} — the only persisted lifecycle representation. The goal
    schema is closed: a row
    carrying any other field fails to decode.

    Reading. The store is read through one closed sum,
    {!source}. There is no reader that returns a state or a list on its own:
    a store this build cannot read is {!Unavailable}, never an empty state,
    and the only empty state is {!Uninitialized} (neither goals.json nor its
    mirror exists). The mirror is reported inside {!unavailable} as evidence
    of drift and is never served as the current state. {!load_source} only
    inspects and reads: it creates no directory, moves no file and logs nothing.

    Writing. Every read-modify-write holds the goals file lock, calls
    {!load_source} under it, and on {!Unavailable} returns a typed error
    carrying the {!unavailable} value without touching either file. Acquiring
    the lock can itself fail before the source is read. The first write on an
    {!Uninitialized} store creates it.

    Every type is exposed concretely because external callers construct goal
    records by literal, pattern-match on every constructor and read record
    fields directly. *)

type goal_id_error = Goal_id_rule.error = Goal_id_blank | Goal_id_padded of string

val goal_id_error_to_string : goal_id_error -> string
val validate_goal_id : string -> (unit, goal_id_error) result
(** {!Goal_id_rule.validate}: a nonblank Goal ID without leading or trailing
    [String.trim] whitespace. It does not prove Goal membership or that
    historical stored IDs follow this rule. *)

(** {1 Goal record} *)

type goal = Goal_document.goal = {
  id : string;
  criterion_revision : string;
  title : string;
  measure : Goal_measure.t;
  procedure : string;
  due_date : string option;
  priority : int;
  phase : Goal_phase.t;
  last_review_note : string option;
  last_review_at : string option;
  created_at : string;
  updated_at : string;
}
(** A workspace-shared goal. Creation and transition actors are event
    provenance. [priority] is {!min_priority} (listed first) to
    {!max_priority}: a write outside it is {!Rejected} and a stored row
    outside it does not decode. *)

val min_priority : int
val max_priority : int

val priority_in_range : int -> bool
(** Whether an int is a Goal priority. *)

type criterion = Goal_document.criterion = Criterion of {
  revision : string;
  title : string;
  measure : Goal_measure.t;
  procedure : string;
}

val criterion_of_goal : goal -> criterion
val criterion_equal : criterion -> criterion -> bool
val criterion_to_yojson : criterion -> Yojson.Safe.t
val criterion_of_yojson : Yojson.Safe.t -> (criterion, string) result

val goal_to_yojson : goal -> Yojson.Safe.t

(** {1 State} *)

type event_kind = Goal_document.event_kind =
  | Created
  | Updated
  | Phase
  | Edited
  | Proof_reopened
  | Criterion_reviewed
  | Measured

type pending_event = Goal_document.pending_event = {
  event_id : string;
  goal_id : string;
  store_revision : int;
  recorded_at : string;
  kind : event_kind;
  payload : Yojson.Safe.t;
}
(** One intent in the goals.json outbox: a {!Goal_event_row} encoded,
    waiting for {!flush_pending_events} to move it to the ledger. *)

val event_kind_to_string : event_kind -> string
val pending_event_to_yojson : pending_event -> Yojson.Safe.t

type state = Goal_document.state = {
  version : int;
  updated_at : string;
  goals : goal list;
  pending_events : pending_event list;
  measurement_revision_bound : int option;
}
(** On-disk shape persisted to {!goals_path}. [version] increments on every
    write so concurrent readers detect drift. A known [measurement_revision_bound]
    certifies that no later revision through [version] recorded a measurement.
    No such claim is made when the field is absent. *)

module Goal_id_map : Map.S with type key = string

type prepared_state = {
  state : state;
  goals_by_id : goal Goal_id_map.t;
  sorted_goals : goal list;
}
(** Immutable pre-indexed view of {!state}: [goals_by_id] provides O(log G)
    lookup by [goal_id], and [sorted_goals] provides goals sorted by
    [(priority asc, updated_at desc)]. Cached content-addressed by
    {!load_source}, {!list_goals_result}, and {!load_goals_by_id_result};
    callers must treat the returned record and its nested lists as immutable. *)

val prepare_state : state -> prepared_state
(** Build a {!prepared_state} from [state] in O(G log G). *)

(** {1 Rollup} *)

type rollup = {
  active_count : int;
  verifying_count : int;
  awaiting_confirmation_count : int;
  done_count : int;
  dropped_count : int;
  paused_count : int;
  blocked_count : int;
}
(** Aggregate counts produced by {!compute_rollup}. *)

val rollup_to_yojson : rollup -> Yojson.Safe.t

val compute_rollup : goal list -> rollup
(** Field-wise count of goals per {!Goal_phase.t}. Single pass. *)

(** {1 Persistence paths} *)

val goals_path : Workspace_utils.config -> string
(** [{!Workspace_utils.masc_dir} / "goals.json"]. The mirror is this path
    with [".last-good"] appended. *)

val goal_events_path : Workspace_utils.config -> string
(** [{!Workspace_utils.masc_dir} / "goal_events.jsonl"]: the Goal audit event
    ledger that {!append_audit_event} and {!flush_pending_events} append to. *)

(** {1 Source} *)

type source =
  | Uninitialized
      (** Neither goals.json nor its mirror exists. The only empty state. *)
  | Available of state
      (** goals.json decoded. The mirror was not opened. *)
  | Unavailable of unavailable

(** Re-exported from {!Goal_store_unavailable} (masc_types) with a manifest,
    so the task-creation contract below this library can carry the same
    value while every constructor stays addressable as [Goal_store.X]. *)
and unavailable = Goal_store_unavailable.t =
  { file : string  (** {!goals_path}. *)
  ; reason : reason
  ; mirror : mirror_status
      (** The mirror at the same moment. Shown, never served. *)
  ; reset_step : reset_step
  }

and nonregular_kind = Goal_store_unavailable.nonregular_kind =
  | Nonregular_directory
  | Nonregular_character_device
  | Nonregular_block_device
  | Nonregular_symbolic_link
  | Nonregular_fifo
  | Nonregular_socket

and reason = Goal_store_unavailable.reason =
  | Missing_after_init  (** goals.json is absent and the mirror is not confirmed absent. *)
  | Unreadable of Unix.error
      (** An inspection, open or read error. Following [ENOENT], an observed
          non-directory ancestor can also be reported as [ENOTDIR]. *)
  | Nonregular of nonregular_kind
      (** The primary path or opened descriptor had this nonregular kind. *)
  | Not_json of string  (** The bytes are not JSON. *)
  | Schema_rejected of { field : string; detail : string }
      (** JSON, but this build's decoder refused member [field]. [field] is
          usually the JSON member name ([criterion_revision], [phase], …).
          ["$"] can name the document root, while ["goals"] can name a Goal
          row. A member name that is not plain printable ASCII is reported at
          its containing location. *)

and mirror_status = Goal_store_unavailable.mirror_status =
  | Mirror_absent
  | Mirror_unreadable of Unix.error
      (** The same error and ancestor-inspection meanings as {!Unreadable}. *)
  | Mirror_nonregular of nonregular_kind
      (** The mirror path or opened descriptor had this nonregular kind. *)
  | Mirror_decodes of { goal_count : int; updated_at : string }
      (** Evidence of how far the primary drifted from the last commit. *)
  | Mirror_rejected of reason

and reset_step = Goal_store_unavailable.reset_step =
  | Repair_field of string  (** Inspect and repair this named location. *)
  | Reset_goal_store  (** Move the store aside. *)
  | Restore_permission  (** [Unreadable EACCES]. *)
  | Inspect_path  (** Inspect file paths, links and mounts before recovery. *)

val load_source : Workspace_utils.config -> source
(** Inspects and reads goals.json, and the mirror only when the primary did
    not decode. Regular files reached through symlinks remain readable;
    observed nonregular files are unavailable. Creates no directory, moves
    no file, writes nothing, logs nothing. Path inspection and open are not
    atomic against an unrelated process replacing the path: opening a FIFO
    that replaced a regular path can wake a writer, and a replacement device
    can run its open operation. *)

type lookup =
  | Goal_found of goal
  | Goal_absent  (** The store read ({!Available} or {!Uninitialized}) and holds no such id. *)
  | Store_unavailable of unavailable

val find_goal : Workspace_utils.config -> goal_id:string -> lookup

type creation_row = Creation_absent | Creation_found of goal | Creation_ambiguous

val read_creation :
  Workspace_utils.config -> goal_id:string -> (creation_row, unavailable) result
(** Looks up a canonical ID using the same identity rule as [Require_absent].
    A padded alias or a duplicate prevents a reliable match. This read reserves
    nothing. A retry still has to request [Require_absent] under the write lock. *)

val unavailable_to_string : unavailable -> string
(** {!Goal_store_unavailable.to_string}: one line naming the reason
    constructor, the field when there is one, the file, the mirror status and
    the reset step. For surfaces whose terminus is a string (the verifier's
    WARN line, a test's failure message). Render
    at the very end; never branch on the output. The typed tool/HTTP envelope
    is {!Goal_unavailable_envelope}. *)

val list_goals_result :
  Workspace_utils.config -> ?phase:Goal_phase.t -> ?kind:Goal_phase.Kind.t -> unit ->
  (goal list, unavailable) result
(** {!load_source} filtered by [phase] and sorted by
    [(priority asc, updated_at desc)]. {!Uninitialized} is [Ok []] — the one
    legitimate empty list; {!Unavailable} is the typed error. *)

val load_goals_by_id_result :
  Workspace_utils.config -> (goal Goal_id_map.t, unavailable) result
(** Immutable [goal_id -> goal] map from {!load_source}. {!Uninitialized} is
    [Ok Goal_id_map.empty]; {!Unavailable} is the typed error. *)

val goals_of_task_result :
  Workspace_utils.config -> task_id:string -> (goal list, string) result
(** The Goals a Task is linked to, ordered by Goal id, from the primary link
    registry. A linked Goal that is not in the store is an error. *)

(** {1 State I/O} *)

val write_state : Workspace_utils.config -> state -> unit
(** Direct overwrite of {!goals_path}, then a best-effort mirror update with
    the supplied state. An observed mirror symlink is left in place and a
    mirror failure is logged after the primary write succeeds. Used by tests that need a
    deterministic initial state. Takes no lock and does not read first;
    production writers go through the locked read-modify-write operations below. *)

val notify_projection_change : Workspace_utils.config -> unit
(** Run the Goal projection mutation hook without advancing the projection
    generation: for a change the planning projection shows and the Goals tree
    does not, such as the verifier's in-process observations. *)

val projection_source_changed : Workspace_utils.config -> unit
(** A Goal projection source kept outside the Goal file (the audit event
    ledger, the verification ledger, the measurement store) was published. Advance the projection
    generation and run the Goal projection mutation hook. Callers run it under
    their store lock after the primary write; the hook must not yield or
    reenter the Goal store. *)

val write_state_result :
  Workspace_utils.config -> state -> (unit, string) result
(** Result-returning variant of {!write_state}. Publish through the shared local
    JSON writer for every workspace backend, matching {!load_source}'s local
    primary authority. Advance projection generation after primary publication;
    a subsequent recovery mirror failure is logged and still [Ok ()]. An
    observed mirror link is left in place and treated as a mirror failure.
    This check does not lock out unrelated processes replacing paths. *)

type write_error =
  | Store_unavailable of unavailable
      (** {!load_source} was {!Unavailable}; no file was touched. *)
  | Goal_not_found of string  (** The id; also on an {!Uninitialized} store. *)
  | Goal_identity_ambiguous of string
      (** The decoded primary has more than one row with this Goal ID. *)
  | Rejected of string
      (** The callback's own error, or a callback result the store refused
          (identity replaced, title, measure or procedure missing). *)
  | Persist_failed of string  (** The write after a successful read failed. *)

val write_error_to_string : write_error -> string

(** {1 Single-goal operations} *)

val transact_goal_with_input_state :
  ?effects:(goal -> 'a -> Goal_event_row.t list) ->
  ?on_primary_commit:(goal -> 'a -> unit) ->
  Workspace_utils.config -> goal_id:string ->
  (state -> goal -> (goal * 'a, string) result) -> (goal * 'a, write_error) result
(** The callback can read the exact input state and pending events of this
    transaction while the Goal lock is held. The measurement receipt owns
    its entire revision, so [Measured] must be the sole outbox row.
    Measurements and reviews pass their committed decoders before the write. *)

val criterion_review_recorded :
  Workspace_utils.config -> state:state -> goal_id:string ->
  request_id:string -> criterion_revision:string -> Goal_event_row.criterion_verdict ->
  (bool, string) result
(** Reconcile an unacknowledged review against the outbox and the committed
    ledger. Call inside {!transact_goal_with_input_state} with its input
    state. A conflicting identity or unreadable ledger refuses a replay. *)

val transact_goal :
  ?effects:(goal -> 'a -> Goal_event_row.t list) ->
  ?on_primary_commit:(goal -> 'a -> unit) ->
  Workspace_utils.config -> goal_id:string ->
  (goal -> (goal * 'a, string) result) -> (goal * 'a, write_error) result
(** Holds the Goal file lock across an authoritative primary read, callback and
    conditional write. [on_primary_commit] observes its committed value before
    projection, mirror or ledger delivery and must not perform I/O. Refuses a duplicated decoded Goal ID before the callback
    or effects run. A callback may acquire the verification ledger lock;
    it must not acquire this Goal lock again. A callback [Error] is returned
    as {!Rejected}.

    [effects] runs after every accepted callback, with the goal as this commit
    leaves it, and names the ledger rows the commit adds. The store fills each
    row from the goal before and after the commit and queues it in the outbox
    in the same write; no delivery runs under the lock. A goal that did not
    change is written only when [effects] names rows, and its row stays as it
    was. With neither a change nor a row nothing is written, so a replayed
    transaction whose [effects] answers [[]] adds no intent. A
    [Phase_changed] row for a commit that kept the phase is {!Rejected}:
    goals.json is not written, and what the callback already wrote to another
    store stays. *)

type delete_goal_outcome =
  | Deleted
  | Deleted_with_orphaned_links of string

type delete_goal_error =
  | Unknown_goal of string
  | Ambiguous_goal of string  (** The decoded primary has multiple rows for the id. *)
  | Store_unavailable of unavailable
  | Persistence_failed of string  (** The write after a successful read failed. *)

val delete_goal_error_to_string : delete_goal_error -> string

val delete_goal :
  Workspace_utils.config ->
  goal_id:string ->
  (delete_goal_outcome, delete_goal_error) result
(** Removes the uniquely matched goal. A duplicate decoded id is refused before
    any Goal write or Goal-task link cleanup.

    Returns [Error (Unknown_goal _)] when the id is unknown (including on an
    {!Uninitialized} store) and no delete was committed. Goal-task link
    cleanup is best-effort across separate files; a cleanup failure returns
    [Ok (Deleted_with_orphaned_links _)] after the goal delete has already
    been committed. *)

(** Run a dependent mutation while all referenced Goals exist in the primary
    store. Lock order: Goal, backlog, goal-task links. The callback must not
    acquire the Goal lock again. An empty list performs no Goal store access. *)
type goal_reference_error =
  | Goal_source_unavailable of unavailable
  | Goal_lock_failed of Masc_domain.masc_error
      (** The goals file lock could not be taken; the store was not read. *)
  | Goal_missing of string
      (** The first id absent from the store (every id, on {!Uninitialized}). *)

val with_existing_goals :
  Workspace_utils.config -> goal_ids:string list -> (unit -> 'a) ->
  ('a, goal_reference_error) result

type assignable_goal_error =
  | Assignment_source_unavailable of unavailable
  | Assignment_lock_failed of Masc_domain.masc_error
  | Assignment_goal_missing of string
  | Assignment_goal_ambiguous of string
  | Assignment_goal_closed of { goal_id : string; phase : Goal_phase.t }

val with_assignable_goals :
  Workspace_utils.config -> goal_ids:string list -> (unit -> 'a) ->
  ('a, assignable_goal_error) result
(** Validate every canonical Goal ID against one primary-store observation
    and hold the Goal lock through the callback. Each ID must name exactly one
    row with no whitespace alias, and the Goal must not be completed or
    dropped. The first invalid ID is reported in input order. An empty list
    performs no Goal store access. The callback follows the Goal -> backlog ->
    links lock order and must not re-enter the Goal store. *)

val with_assignable_goal :
  Workspace_utils.config -> goal_id:string -> (unit -> 'a) ->
  ('a, assignable_goal_error) result
(** Single-Goal form of {!with_assignable_goals}. *)

val validate_state_json : Yojson.Safe.t -> (unit, string) result
(** Pure current-schema validation for the setup CLI. Does not read, repair
    or write a store; the rejection is rendered as one sentence naming the
    member. *)

(** Persist audit attribution atomically with the upsert. Events retain the
    store revision assigned under the Goal lock and survive every mutation. *)
type upsert_precondition =
  | Unconditional
  | Require_absent
  | Require_current of
      { criterion_revision : string
      ; priority : int
      ; due_date : string option
      ; phase : Goal_phase.t
      }

type due_date_update = Keep_due_date | Clear_due_date | Set_due_date of string

val upsert_goal_with_events :
  Workspace_utils.config -> actor:Goal_event_row.caller -> ?id:string -> ?title:string ->
  ?measure:Goal_measure.t -> ?procedure:string -> ?due_date:due_date_update -> ?priority:int ->
  ?precondition:upsert_precondition ->
  unit -> (goal * [ `created | `updated of goal ] * pending_event list, write_error) result
(** Creates a new goal when [id] is omitted (mints [goal-<ms>-<4 hex digits>]
    internally), updates the matched row otherwise. Returns the resolved goal
    paired with [`created], or [`updated previous] carrying the row as it was
    before this write, read inside the write lock. The caller records what
    changed. Multiple decoded rows for the resolved ID return
    {!Goal_identity_ambiguous} without a write. Every accepted upsert commits a new store version, including an
    update whose editable fields are unchanged. An edit to the title,
    [measure] or [procedure] moves a
    [Verifying], [Awaiting_confirmation] or [Completed] goal back to
    [Executing]. Suspended Goals stay suspended with restore target [Executing].
    An edit to [due_date] or [priority] moves no phase.

    {!Rejected}:
    - [title] required for new goals (omit / blank on a new goal id).
    - [Set_due_date] with a value that {!Goal_due.read} cannot read, on both
      creation and update. Nothing is written. [Keep_due_date] (the default)
      preserves the stored date, and [Clear_due_date] removes it.
    - [priority] outside {!priority_in_range}, on both creation and update.
      Nothing is written; the value is not moved to the nearest bound.
    - [measure] and a non-blank [procedure] are both required
      whenever the upsert creates a new row — including an explicit
      previously-unknown [id]. The create/update split is decided inside the
      write lock on the freshly decoded state, so an undecodable store is
      {!Store_unavailable}, never this one.
    - An actual change to an existing row's [title], [measure] or
      [procedure] requires a non-blank title and procedure.
      Omitted fields retain their stored values. The merged criterion is
      checked inside the write lock before minting its revision or writing
      events. This is an input invariant, not semantic feasibility admission.
      Unchanged historical criteria do not prevent priority/due-date updates
      or lifecycle operations; a criterion edit must repair the whole
      effective condition. Rejection preserves the store, proof identity and
      pending events.
    - Creation input check: a new row needs a
      non-blank [title] on every create path, including an explicit unknown
      [id]. The due date is a UTC calendar day and falls due at 23:59:59
      UTC, independent of the operator's time zone.

    [Require_absent] refuses an existing raw ID or its trimmed alias under the
    Goal write lock. It never updates an existing Goal.
    [Require_current] only updates the Goal whose criterion revision, priority,
    due date and full lifecycle phase still match the caller's read. A missing
    row is {!Goal_not_found} and a changed row is {!Rejected}. *)

(** Idempotently publish pending audit rows and acknowledge them under the Goal
    lock. A failed append keeps all intents; an acknowledgement failure retains
    already-published IDs for a safe retry. When rows are appended, the Goal
    projection mutation hook runs under the lock; it must not yield or reenter
    the Goal store. *)
val flush_pending_events : Workspace_utils.config -> (unit, string) result

(** Append to the shared Goal audit ledger with the same cross-process durable
    lock as outbox delivery. Does not acquire the Goal lock and may be called
    from an existing Goal transaction. *)
val append_audit_event : Workspace_utils.config -> Yojson.Safe.t -> (unit, string) result

(** Publish existing outbox intents before appending a later ordinary event.
    Requires the caller to hold the Goal lock. *)
val append_audit_event_after_pending_locked : Workspace_utils.config -> Yojson.Safe.t -> (unit, string) result

val goals_filename : string
(** The goal ledger below [<base>/.masc]. *)

val goal_events_filename : string
(** The goal event log below [<base>/.masc]. *)
