(** Schedule projection owner — sole producer of
    [masc.dashboard.scheduled_automation.v1].

    Served by [GET /api/v1/dashboard/scheduled-automation] on both the HTTP/1
    router and the H2 gateway. No other module renders this projection, and it
    is not embedded in any other response. *)

val schedule_projection_selected_request_limit : int
(** Row ceiling for a page narrowed by a selector. Its own number, larger than
    the fleet cap, because a request already narrowed to one target or to the
    live schedules does not need the bound that exists to keep a whole-store
    scan small. *)

val scheduled_automation_dashboard_json :
  ?payload_target:string ->
  ?active_only:bool ->
  ?cursor:string ->
  Workspace.config ->
  Yojson.Safe.t
(** Renders the read-only dashboard projection for scheduled internal
    automation. This summarizes the schedule store as a small FSM envelope
    plus recent request rows; it does not refresh due state or run work.

    [payload_target] narrows every part of the response about schedules --
    rows, counts, FSM envelope, and signals -- to the schedules aimed at that
    target, and the response echoes it in [payload_target_selector] so a
    scoped page cannot be read as the fleet's. [active_only] (default [false])
    narrows the same parts to the schedules that are not terminal, and the
    response echoes it in [active_only_selector]; the two selectors combine.
    Scoped wake counts and signals use the selected schedule instances.
    The fleet page caps at 20 rows with active ones first; narrowed pages use
    their own limit. An unscoped page also lists the distinct [keeper_targets]
    in its selection, including targets beyond the current page. A page
    already narrowed to a target returns [null] for this inventory.
    [next_cursor], when present, continues the same selection's ordering. A
    cursor from another selection or a malformed cursor yields
    [status=invalid_cursor] rather than an empty page. Pages are independent
    store observations, not a snapshot: a schedule changed or created between
    reads can move across the boundary. [page_cursor] echoes the accepted
    cursor, or null on the first page. [truncated] says the page does not
    contain the whole selection, not that a next page exists; use
    [next_cursor] for that decision.

    Reads the schedule ledger from disk. The caller owns worker dispatch
    through the list cache or [Domain_pool_ref.submit_io_or_inline].

    Keeper queue evidence includes pending, committed terminal/transfer
    projection and exact retired receipts. It reuses the dispatch resolver's
    latest-incarnation, conflict and transfer semantics, with complete lock-free
    owner observations captured before reaction ledger reads. Compact source
    receipts are verified against the exact occurrence's dispatch source hash.
    Per-owner coherence does not imply a global cross-store transaction.

    Keeper queue evidence uses a lock-free, non-compacting durable observer.
    Reaction evidence follows each occurrence to its resolved queue owner,
    with one ledger read per Keeper for the bounded request rows.
    A GET therefore never enters the queue-owner transaction boundary
    and never rescans one Keeper's complete reaction ledger per row.

    Each request row carries [runner_hold]: the occurrence the schedule
    runner's newest successful tick held back for that schedule, read from
    [Schedule_runner_status] (the list [/health] reports as
    [schedule_runner.held]), or [null] when it holds none. Its [observed_at]
    is when that tick decided the hold. The response carries the runner's
    status word once, as [schedule_runner.status] -- the word [/health]
    reports, with the same threshold -- because a tick that fails does not
    re-read the list, and only that word says whether a hold is current. The
    object carries nothing else, so a page scoped to one target does not carry
    the fleet's holds or counts.

    A ledger read failure is reported, not hidden: [status] is ["unknown"],
    [counts] / [request_count] / [fsm.active_count] are [null], and
    [schedule_store_read_error] carries the reason. Consumers must render that
    as unknown rather than as zero schedules. *)

val scheduled_automation_failures_json : Workspace.config -> Yojson.Safe.t
(** [GET /api/v1/dashboard/scheduled-automation/failures] returns the complete
    inbox selection in fleet order. Only the latest wake of the current
    instance of each non-cancelled schedule can qualify. A confirmed failed
    Keeper turn takes precedence over dispatch failure or interruption.
    Missing, unreadable, conflicting or quarantined reaction evidence cannot
    establish a failed turn. Schedule-store errors return [status=unknown].
    This reads the schedule store once and observes each resolved owner's
    ledger in a batch. The HTTP route owns worker dispatch. *)

val scheduled_automation_exact_lookup_json :
  Workspace.config -> now:float -> schedule_id:string -> Yojson.Safe.t
(** Renders one exact schedule through the same request-row encoder as the
    aggregate projection. The closed [status] is [found], [not_found],
    [unavailable], or [invalid_id]. The retained [wakes] and [prior_wakes]
    carry each wake's own dispatch receipt and the reaction evidence for its
    resolved queue owner, observed in one batch per Keeper. *)

val runner_page_view : now:float -> Schedule_runner_status.snapshot -> Yojson.Safe.t
(** The part of the fleet schedule list the schedule runner's record decides:
    its status word and each hold it reports, as the list writes them. Two
    snapshots with equal views give the same list. *)
