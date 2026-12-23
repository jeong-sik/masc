(** The payout worker (RFC-goal-candle-ledger 3.2, step 3).

    One daemon per server. It runs {!Candle_payout_owed.record_later_runs} and
    then {!Candle_candidates.drain_once} when it starts and again each time it is
    woken. Nothing wakes it by a timer of its own: the operator's confirmation
    and the end of a payout wake it, and so does the maintenance tick, which is
    how source and transport failures are tried again. Each Goal has
    at most one in-flight appraisal fiber, so a slow provider does not block
    another Goal. A held candidate window is not appraised. A wake that arrives
    while a pass runs is kept, so no pass misses it.

    [Candle_payout_laws] says when a payout is looked at again. A rejection
    waits for the next event. An event stays with each open payout until a call
    has used it, and pays for one further asking of a lost judgment. *)

val start : ?appraiser_declaration_changed:(unit -> bool) -> sw:Eio.Switch.t -> appraise:(Candle_payout_laws.wake -> Candle_appraisal.runner) -> config:Workspace_utils_backend_setup.config -> unit -> unit
(** Starts the daemon in [sw], which is an event for every open payout. A second
    start for the same base path is refused with a log line, and so is a start
    for another base path while one runs. The daemon stops with [sw].
    [appraise] is told whether an event or a pulse asks.

    A changed payout policy is an event too, and so is each start of the
    appraiser's worker process, which [appraiser_declaration_changed] reports.
    That process is started for a changed declaration, and again when it ended by
    itself, so every start asks for the lost judgments once more. The next
    enabled pass sees both, also for a payout that is in flight. *)

val wake : unit -> unit
(** Tells the running worker that something happened which can make an appraisal
    come out differently, and asks for a pass. Does nothing when none runs. *)

val after_confirmation :
  Workspace_utils_backend_setup.config
  -> Goal_store.goal
  -> Goal_verification.verdict
  -> Goal_verification.confirmation
  -> (unit, string) result
(** {!Candle_payout_owed.record} with the wall clock, in the shape
    {!Workspace_goals.confirm_completion} takes. A row that it wrote wakes the
    worker, which does not need the Goal's lock. *)

val pulse : unit -> unit
(** Asks for a pass without an event. It retries source and transport failures,
    reads attempts that have no answer yet, and lets the pass see a changed
    policy or a started appraiser. *)
module For_testing : sig
  val await_idle : ?goal_id:string -> unit -> unit
  (** From the worker's Eio domain, wait until queued passes have run and
      appraisals are no longer in flight. With [goal_id], other Goals may
      remain in flight. A retained or rejected obligation can be idle, so
      check the ledger separately. Call inside the running worker's scope. *)

  val await_held : goal_id:string -> unit Eio.Promise.t -> bool
  (** Wait for an appraisal that the fixture holds until explicitly released.
      Returns [false] if the worker finishes without entering the appraisal. *)
end
