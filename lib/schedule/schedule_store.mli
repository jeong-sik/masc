(** Durable store for scheduled internal automation requests.

    This layer records schedule intent and generic wake attempts. It
    deliberately does not authorize or execute payload effects. *)

type state =
  { version : int
  ; updated_at : float
  ; schedules : Schedule_domain.schedule_request list
  ; wakes : Schedule_domain.wake_record list
  }

module Schedule_id_map : Map.S with type key = string
module Schedule_id_set : Set.S with type elt = string

(** The caller-requested transitions that only a [Scheduled] or [Due]
    request accepts. *)
type attempted_transition =
  | Modify_schedule
  | Cancel_schedule
  | Cancel_for_consumer_retirement
      (** {!cancel_matching}: the schedules of a consumer that is being
          retired, which a wake still in delivery holds back. *)

val attempted_transition_to_string : attempted_transition -> string

type mutation_authority =
  | Operator_authority
  | Named_authority of
      { name : string
      ; wake_keeper_name : Schedule_domain.schedule_request -> string option
      }
(** Constructed from the trusted dispatch caller, never call arguments.
    A named caller changes rows it scheduled or rows that wake it. The
    consumer supplies its canonical, read-only wake-target projection because
    this library treats payloads as opaque. [None] means no Keeper target.
    Both current-row and replacement ownership are checked under the ledger
    mutation lock; an earlier observation grants no authority. *)

type recovery_cause =
  | Primary_missing
  | Primary_unusable
  | Finished_unusable
      (** The ledger can be read, but the file of finished schedules beside it
          cannot. *)

type queue_check = Before_withdrawal | After_withdrawal

type queued_wake_withdrawal_error =
  | Discovery_unavailable of
      { check : queue_check; directory_entry : string option; detail : string }
  | Invalid_keeper_directory of
      { check : queue_check; directory_entry : string; detail : string }
  | Keeper_queue_unreadable of
      { check : queue_check; keeper_name : string; detail : string }
  | Keeper_transfer_pending of { check : queue_check; keeper_name : string }
  | Keeper_withdrawal_failed of { keeper_name : string; detail : string }
  | Keeper_wake_still_pending of { keeper_name : string }

type store_error =
  | Schedule_already_exists
  | Schedule_not_found
  | Not_schedule_owner of
      { schedule_id : string
      ; caller : string
      ; scheduled_by_id : string
      ; wake_target : string option
      }
  | Invalid_initial_status of string
  | Invalid_timing of string
      (** A new due time or rule cannot run with the recurrence that would be saved. *)
  | Transition_refused of
      { schedule_id : string
      ; current : Schedule_domain.schedule_status
      ; attempted : attempted_transition
      ; last_wake : Schedule_domain.wake_record option
      }
      (** The request is [Running] or terminal. [current] is the status the
          store read under its lock, and [last_wake] is that instance's
          newest wake, so a refused caller sees what already happened
          without a second read. *)
  | Occurrence_may_have_begun of { schedule_id : string; due_at : float }
      (** {!update_request} refused a [Due] request whose occurrence may have
          begun. [due_at] is that occurrence's. The runner settles it on a
          later pass. *)
  | Changed_due_already_past of
      { schedule_id : string
      ; stored_due_at : float
      ; due_at : float
      ; now : float
      }
      (** {!update_request} refused a replacement whose due time differs from
          the stored one at whole-second resolution and is before [now], the
          updating call's clock cut to the whole second. *)
  | Interval_below_runner_tick of
      { schedule_id : string
      ; below : Schedule_domain.interval_below_runner_tick
      }
      (** {!insert_request} or {!update_request} refused an [Interval] shorter
          than the schedule runner's passes for one run. See
          {!Schedule_domain.interval_fires_as_declared}. *)
  | Expiry_before_reachable_due of
      { schedule_id : string
      ; expiry : Schedule_domain.expiry_before_reachable_due
      }
      (** {!insert_request} or {!update_request} refused an [expires_at] that
          falls at or before [due_at + runner_tick_sec]. See
          {!Schedule_domain.expiry_reaches_first_due}. *)
  | Running_wake_absent of { schedule_id : string }
      (** A [Running] request has no wake record at all to settle or
          recover. *)
  | Running_wake_settled of
      { schedule_id : string
      ; wake : Schedule_domain.wake_record
      }
      (** A [Running] request whose newest wake already succeeded or failed,
          so there is no running wake to settle or recover. *)
  | Schedule_not_due_candidate
  | Running_attempt_superseded of { schedule_id : string }
      (** The authoritative ledger proves this capability no longer denotes
          the current attempt or its already applied verdict. No write occurs. *)
  | Running_attempt_unavailable of { schedule_id : string; reason : string }
      (** Authority could not be established, including a non-authoritative
          read, unidentified/contradictory wake, or another workspace/backend.
          This is an error, never evidence of supersession. *)
  | Stale_instance of
      { schedule_id : string
      ; expected : string
      ; found : string
      }
      (** [update_request] was told which instance it replaces and the stored
          row is another one: the schedule was replaced after the caller read
          it. No write occurs. *)
  | Queued_wake_withdrawal_failed of
      { schedule_id : string; failure : queued_wake_withdrawal_error }
  | Persistence_failed of string
  | Primary_ledger_unavailable of recovery_cause
      (** A readable recovery mirror is available, but the primary is missing
          or unreadable, or the file of finished schedules is unreadable. The
          mirror is observation only: no mutation, startup recovery or runner
          tick may promote it to authoritative state. *)
  | Corrupt_ledger of
      { primary_err : string
      ; recovery_err : string option
      }
      (** Returned by mutating functions when at least one of the
          ledger and its [.last-good] recovery file exists and no state can be
          parsed from either. [recovery_err] is [None] when no recovery file
          exists. The mutation is refused so the surviving bytes are NOT
          overwritten. *)

type failure_scope = Occurrence_failure | Schedule_failure

type running_recovery_reason =
  | Retryable_dispatch_failure of string
  | Interrupted_by_process_restart

val running_recovery_reason_to_string : running_recovery_reason -> string

val store_error_to_string : store_error -> string

type read_error =
  | Corrupt_read_ledger of
      { primary_err : string
      ; recovery_err : string option
      }
      (** Read-only access found ledger bytes on disk that yield no state. *)

val read_error_to_string : read_error -> string

(** Raised by [read_state]/[get_schedule] when ledger bytes exist but yield no
    state. Read paths have no [result] channel, so they fail loud instead of
    returning an empty list. Mutating paths report [Corrupt_ledger] instead. *)
exception
  Corrupt_ledger_exn of
    { primary_err : string
    ; recovery_err : string option
    }

(** Read-only snapshot of every kept schedule, finished ones included. Returns an
    empty state only when neither the ledger nor its [.last-good] recovery file
    exists and none has finished; when the ledger is gone but the
    recovery file parses, the recovered state is returned and the substitution is
    logged. Raises {!Corrupt_ledger_exn} when ledger bytes exist but yield no
    state. Never writes to disk. *)
val read_state : Workspace_utils.config -> state

(** Result-returning read-only snapshot. Returns an empty state only when neither
    the ledger nor its [.last-good] recovery file exists, the recovered state
    when the ledger is gone but the recovery file parses, and
    [Error (Corrupt_read_ledger _)] when ledger bytes exist but yield no state.
    Never writes to disk. *)
val read_state_result : Workspace_utils.config -> (state, read_error) result

val install_change_observer : (base_path:string -> unit) -> unit
(** Observe an attempted ledger publication after its mutation lock is
    released. The callback is an invalidation, not a receipt: a failed write
    may have landed. Calls that do not attempt a write do not notify. The
    callback runs on the caller, so it must be short and non-yielding; it must
    not perform network fanout. *)

val replace_change_observer_if_current :
  current:(base_path:string -> unit) -> replacement:(base_path:string -> unit) -> bool
(** Replace a switch-owned observer only if no successor has installed one. *)

val with_ledger_lock : Workspace_utils.config -> (unit -> 'a) -> 'a
(** Serialize a composed durable transfer through its target projection with
    schedule mutation. Acquire any ordered Keeper intake fences before this
    lock and durable queue locks inside it. Never call this from a store
    mutation callback, which already owns the ledger lock. *)

val with_ledger_lock_r :
  Workspace_utils.config -> (unit -> 'a) -> ('a, Masc_domain.masc_error) result
(** {!with_ledger_lock} with a lock that could not be taken as a value. The
    function did not run then. *)

type read_source =
  | Uninitialized
  | Primary_ledger
  | Recovery_mirror of recovery_cause

val read_state_observed :
  Workspace_utils.config -> ((state * read_source), read_error) result
(** The same read as [read_state_result], retaining whether the primary or
    recovery mirror supplied it. A recovered state's counts are observations
    of that mirror, not authoritative totals or bounds on the missing primary.
    [Primary_unusable] and [Finished_unusable] include read, JSON and
    ledger-schema failures; raw diagnostics remain in the store's existing
    warning/error channel. *)

val state_of_yojson : Yojson.Safe.t -> (state, string) result
(** What one of the two files holds. [read_state] joins them. *)

val find_schedule :
  state -> schedule_id:string -> Schedule_domain.schedule_request option

(** How many schedules of a state have an id that begins with a given string.
    Only the one-schedule case carries the schedule. *)
type id_prefix_match =
  | Begins_no_schedule
  | Begins_one_schedule of Schedule_domain.schedule_request
  | Begins_several_schedules

(** The schedules whose id begins with [prefix], an id equal to [prefix]
    included. It is a lookup of the state's id index, not a way to name a
    schedule: callers that change or read one schedule still pass its whole
    id to {!find_schedule}. *)
val schedules_beginning_with : state -> prefix:string -> id_prefix_match

val get_schedule :
  Workspace_utils.config -> schedule_id:string -> Schedule_domain.schedule_request option
val last_wake_for_schedule_instance :
  state ->
  schedule_instance_id:string ->
  schedule_id:string ->
  Schedule_domain.wake_record option

val wakes_for_schedule_instance :
  state ->
  schedule_instance_id:string ->
  schedule_id:string ->
  Schedule_domain.wake_record list
(** Every retained wake of one schedule instance, newest first. Bounded by the
    store's own sweep, not by this call: in-flight wakes all survive and
    terminal ones keep {!terminal_wakes_retained_per_schedule} per schedule.
    [last_wake_for_schedule_instance] is the head of this list. *)

val terminal_wakes_retained_per_schedule : int
(** Terminal wakes the sweep keeps per schedule_id, newest first. A reader of
    a wake list needs this number to know the list is a ceiling rather than a
    complete history. *)

val insert_request :
  Workspace_utils.config ->
  runner_tick_sec:float ->
  ?passes_per_run:int ->
  Schedule_domain.schedule_request ->
  (Schedule_domain.schedule_request, store_error) result
(** Stores a new [Scheduled] request. An active row or a retained note
    reserves its stable ID under the ledger lock. An unreadable note log
    prevents insertion. [passes_per_run] is
    {!Schedule_domain.interval_fires_as_declared}'s. *)

type timing_update =
  | Replace_timing
  | Replace_upcoming of { expected_due_at : float; clock : unit -> float }
  | Keep_timing
  | Keep_recurrence
(** [Keep_timing] reads the current due time, recurrence and expiry under the
    mutation lock. A content editor cannot restore a stale timing snapshot.
    An expiry on the replacement request replaces the stored one; an absent
    expiry keeps it. [Keep_recurrence] replaces the due time and expiry while
    retaining the latest recurrence under the mutation lock: the caller
    supplied a due input but omitted the recurrence kind. Echoing the
    stored second does not require a fresh lookup of its region.
    [Replace_upcoming] replaces the timing only while the observed occurrence
    is still scheduled for the same future instant and the proposed first
    run is still in the future. [clock] reads Unix time under the write lock.
    A pending or advanced occurrence refuses the edit with [Invalid_timing].
    Only [Keep_timing] keeps an omitted expiry. *)

val update_request :
  Workspace_utils.config ->
  authority:mutation_authority ->
  now:float ->
  runner_tick_sec:float ->
  ?passes_per_run:int ->
  ?timing_update:timing_update ->
  ?expected_instance_id:string ->
  ?may_have_begun:(Schedule_domain.schedule_request -> bool) ->
  Schedule_domain.schedule_request ->
  (Schedule_domain.schedule_request, store_error) result
(** Atomically replaces an existing [Scheduled] or [Due] request. The caller
    supplies a newly validated request with the same stable [schedule_id] and
    a fresh [schedule_instance_id], so wakes from the previous definition do
    not become evidence for the replacement. Running and terminal requests
    are immutable. [now] is the updating call's clock: a due time that
    changes and lands before the current whole second is
    [Changed_due_already_past]; the stored due time sent back unchanged is
    accepted whatever the clock says. [timing_update] defaults to
    [Replace_timing]; [Keep_timing] retains the latest stored time, recurrence
    and expiry. [Keep_recurrence] retains only the latest recurrence, while
    replacing due time and expiry. The current row and its replacement must both belong to
    [authority] before any write. Replacement ownership uses the current
    row's scheduler, and the stored requester and scheduler are preserved.
    A replacement that no Keeper wrote ([written_in] is [None]) keeps the
    stored one: its payload can still hold what that Keeper's turn wrote.
    [expected_instance_id] makes the replacement conditional: under the
    mutation lock the stored row must carry that instance id, or the result is
    {!Stale_instance} and nothing is written. A caller that built the
    replacement from a row it read earlier passes the id of that row. The
    authority is checked first, so a caller that may not change the row gets
    {!Not_schedule_owner} and never learns the stored instance id.
    [may_have_begun] is asked, under the ledger lock, about a [Due] request. A
    replacement has an occurrence of its own, so beside one that may have begun
    it would fire a second time for one due time: such a request is
    {!Occurrence_may_have_begun} and nothing is written. Without it no
    occurrence begins before its dispatch. *)

val cancel_request :
  ?expected_instance_id:string ->
  Workspace_utils.config ->
  authority:mutation_authority ->
  schedule_id:string ->
  cancellation:Schedule_domain.cancellation ->
  withdraw_queued_wakes:
    (Schedule_domain.schedule_request ->
     Schedule_domain.cancellation ->
     (unit, queued_wake_withdrawal_error) result) ->
  (Schedule_domain.schedule_request, store_error) result
(** Marks a [Scheduled] or [Due] request [Cancelled], records [cancellation]
    and the cancellation time, and settles its in-flight wake rows. Before
    the write, under the ledger lock, it calls [withdraw_queued_wakes] with the stored request so
    the caller removes the wakes already queued for it; this library has no
    view of those queues. A withdrawal [Error] is [Queued_wake_withdrawal_failed] and
    no schedule ledger change is written; earlier queue withdrawals remain
    durable. [Running] and terminal requests are
    [Transition_refused]. Current-row ownership is checked before the
    withdrawal callback or any write; an unauthorized request has no effects.
    If supplied, [expected_instance_id] also has to match before any withdrawal. *)

val refresh_due :
  ?may_have_begun:(Schedule_domain.schedule_request -> bool) ->
  Workspace_utils.config ->
  now:float ->
  retention_days:int ->
  (state * int, store_error) result
(** Marks stored [Scheduled] requests as [Due] when [due_at <= now], and
    [Scheduled] or [Due] ones as [Expired] when [expires_at <= now]. The
    integer is the number of requests changed.

    [may_have_begun] is asked, under the ledger lock, about a [Due] request
    whose expiry has come. [Expired] says that the occurrence did not run, so
    one that may have begun stays [Due] for its dispatch to settle. Without it
    no occurrence begins before its dispatch.

    The same pass forgets terminal schedules and their wakes when the
    current instance's last finished wake, its recorded cancellation time,
    and any committed note for the schedule are older than [retention_days].
    Notes stay in the log. If the note log cannot be read, the pass reports
    the failure and retains the
    terminal schedules while still marking due work. A schedule that never
    ran has no finishing time and is left to {!prune_completed}. At most a
    bounded number are forgotten per pass. The count is logged separately
    from the returned due count.

    [retention_days] has no default here: how long to keep a finished schedule
    is the caller's policy, and a window this pass silently invented would be
    one an operator cannot change. *)

val terminal_schedule_retention_days : int
(** The window a caller with no policy of its own should pass as
    [retention_days] to {!refresh_due}. *)

type running_attempt
(** Opaque authority for one persisted identified wake in its originating
    workspace/backend. Obtained only from a committed start. All settlement
    methods revalidate this authority against the primary ledger under its
    mutation lock. Recovery mirrors and unidentified historical wakes cannot
    authorize settlement. Repeating the same typed verdict preserves its
    original receipt; supersession and unavailable authority remain distinct
    errors. A replay must preserve the original [now] recurrence anchor. *)

type started_dispatch = private
  { request : Schedule_domain.schedule_request
  ; attempt : running_attempt
  }

val start_due_candidate :
  ?started_at:float ->
  Workspace_utils.config ->
  now:float ->
  candidate:Schedule_domain.schedule_request ->
  (started_dispatch, store_error) result
(** Atomically transitions a due candidate to [Running] and records a
    generic wake attempt. [now] is the tick that found the candidate due;
    [started_at] (default [now]) stamps the wake with the moment the attempt
    began, so a reader can measure the attempt rather than the tick. The
    candidate's instance, due time and payload must still match under the lock. *)

val accept_running :
  ?finished_at:float ->
  Workspace_utils.config ->
  now:float ->
  attempt:running_attempt ->
  ?detail:Yojson.Safe.t ->
  unit ->
  (Schedule_domain.schedule_request, store_error) result
(** Records that a consumer durably accepted asynchronous work. Recurring
    requests advance to their next [Scheduled] occurrence after [now]; one-shot
    requests become [Succeeded]. The matching wake completes immediately as a
    wake-delivery receipt stamped [finished_at] (default [now]); Keeper turn
    results live in the Keeper ledger. Repeated calls for the same verdict must
    retain the original [now], even after later recurrence boundaries pass. *)

val fail_running :
  ?finished_at:float ->
  Workspace_utils.config ->
  now:float ->
  attempt:running_attempt ->
  failure_scope:failure_scope ->
  error:string ->
  (Schedule_domain.schedule_request, store_error) result
(** Records the matching wake attempt as [Wake_failed], stamped [finished_at]
    (default [now]). [Schedule_failure] ends the request as [Failed].
    [Occurrence_failure] advances to the next [Scheduled] occurrence after
    [now], or ends as [Failed] when no future occurrence exists. The tick
    [now], not the attempt's finish time, anchors recurrence advancement. A
    delayed retry must retain that original [now], rather than recompute the
    next occurrence using its later wall-clock observation. *)

val retry_running :
  ?finished_at:float ->
  Workspace_utils.config ->
  now:float ->
  attempt:running_attempt ->
  reason:running_recovery_reason ->
  (Schedule_domain.schedule_request, store_error) result
(** Finishes the current wake attempt as [Failed] (stamped [finished_at],
    default [now]) while returning only the matching schedule to [Due]. Its
    due time and payload remain unchanged, so the next runner tick retries the
    same occurrence identity. *)

val recover_running_on_startup :
  Workspace_utils.config ->
  now:float ->
  (state * int, store_error) result
(** Atomically returns every persisted [Running] schedule to [Due] and finishes
    each exact current occurrence's wake attempt as [Failed]. Exact
    occurrence identity distinguishes an interrupted dispatch attempt. Intended
    for one-time runner startup recovery before any new dispatch can be active.
    The recovery reason is fixed to [Interrupted_by_process_restart]. A mirror
    without readable primary authority returns [Primary_ledger_unavailable]
    without rewriting the ledger or reviving its wakes. *)

val fail_due_candidate :
  ?attempted_at:float ->
  Workspace_utils.config ->
  now:float ->
  candidate:Schedule_domain.schedule_request ->
  error:string ->
  (Schedule_domain.schedule_request, store_error) result
(** Atomically marks a [Due] request [Failed] and records the failed
    wake attempt, started and finished at [attempted_at] (default [now]).
    This is used when a runner-side consumer rejects the payload before work
    starts, so the schedule does not remain due forever. *)

val due_wake_candidates :
  state -> Schedule_domain.schedule_request list
(** Returns all due requests. Authorization of downstream effects belongs to
    the payload consumer. *)

val cancel_matching :
  ?withdraw_queued_wakes:(Schedule_domain.schedule_request list -> (unit, string) result) ->
  Workspace_utils.config ->
  should_cancel:(Schedule_domain.schedule_request -> bool) ->
  (unit, store_error) result
(** Atomically cancels and timestamps every matching [Scheduled] or [Due]
    request for a consumer that is being retired. A matching [Running]
    request refuses the whole call with [Transition_refused] and [Cancel_for_consumer_retirement],
    because wake delivery is still in progress. When [withdraw_queued_wakes] is
    supplied and at least one schedule matches, it runs under the ledger lock
    after primary authority is verified and [Running] schedules have been
    rejected, and before any schedule row turns [Cancelled]. *)

type prune_scope =
  | All_terminal
  | Selected_terminal of { schedule_id : string; instance_id : string }

type prune_receipt =
  { selection : prune_scope
  ; pruned_count : int
  ; pruned_wake_count : int
  }

val prune_completed :
  scope:prune_scope ->
  Workspace_utils.config ->
  (state * prune_receipt, store_error) result
(** A selected deletion matches a terminal request by both ids and removes
    only the wake history of its current and recorded earlier instances.
    [All_terminal] also removes wakes with no remaining schedule id. The receipt counts requests
    and wakes in the deletion itself, separately from routine retention. *)

type note_submission_id
val note_submission_id_of_string : string -> (note_submission_id, string) result

type note_receipt =
  | Recorded_note of Schedule_domain.schedule_note * int
  | Note_submission_conflict

val submit_note :
  expected_instance_id:string ->
  submission_id:note_submission_id option ->
  Workspace_utils.config ->
  schedule_id:string ->
  author_id:string ->
  author_kind:Schedule_domain.actor_kind ->
  body:string ->
  now:float ->
  (note_receipt, store_error) result
(** Reusing a submission by the same author on the same schedule and
    body returns the original immutable note and current count. A different
    schedule or body conflicts. Without an id each call appends. *)

val append_note :
  ?expected_instance_id:string ->
  Workspace_utils.config ->
  schedule_id:string ->
  author_id:string ->
  author_kind:Schedule_domain.actor_kind ->
  body:string ->
  now:float ->
  (Schedule_domain.schedule_note * int, store_error) result
(** Appends a note to one schedule's note history and returns it with the new
    note count for that schedule_id. The ledger load, note identity/count
    derivation and publication run under the schedule-file lock. Publication
    commits the note log alone. A readable
    mirror without primary authority returns [Primary_ledger_unavailable];
    unreadable ledger and mirror return [Corrupt_ledger]. An absent schedule
    returns [Schedule_not_found]. Supply the instance the caller was
    authorized for to refuse a replacement under the same lock.

    Notes are keyed by the stable
    [schedule_id], not the per-instance id, so a definition replacement
    (masc_schedule_update) does not orphan the prose that explains it. Notes
    are append-only: no edit, no removal. *)

type notes_read_error =
  | Corrupt_notes_log of string
  | Corrupt_notes_ledger of read_error

val read_notes_for_request_result :
  Workspace_utils.config ->
  Schedule_domain.schedule_request ->
  (Schedule_domain.schedule_note list option, notes_read_error) result
(** Reads the note history only for the instance the caller authorized.
    [None] means the primary ledger did not confirm it after the read. *)

val read_notes_for_schedule_result :
  Workspace_utils.config ->
  schedule_id:string ->
  (Schedule_domain.schedule_note list, notes_read_error) result
(** Every retained note of one [schedule_id], oldest first. Reads the
    append-only {!schedule_notes_filename} log (cached by file version on
    [FileSystem] backends). The schedule ledger must be readable or recoverable
    for observation. Notes survive terminal state transitions and reads never
    write to disk. *)

val read_notes_for_schedule :
  Workspace_utils.config ->
  schedule_id:string ->
  Schedule_domain.schedule_note list
(** Like {!read_notes_for_schedule_result}, raising {!Corrupt_ledger_exn}
    when the schedule ledger is corrupt or [Failure] when the notes log is
    corrupt. *)

val schedules_filename : string
(** The schedule ledger below [<base>/.masc]: the schedules that can still run,
    with their wakes. Every mutation rewrites it. *)

val finished_schedules_filename : string
(** The schedules that finished and are still kept, with their wakes, beside
    {!schedules_filename} and in the same format. It is written only when what it
    holds changes, and has no recovery mirror. *)

val schedule_notes_filename : string
(** The append-only schedule notes JSONL log below [<base>/.masc]. *)
