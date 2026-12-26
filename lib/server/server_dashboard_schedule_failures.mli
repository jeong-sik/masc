(** The schedules whose newest wake failed, for the Inbox. *)

val to_json : caller:Keeper_access.caller -> Workspace.config -> Yojson.Safe.t
(** [GET /api/v1/dashboard/scheduled-automation/failures]: every failed
    schedule [caller] may read ({!Tool_schedule.schedule_readable_by}), in the
    order of the schedule list ({!Schedule_page}). A row names its target and
    carries the first words of its message, so a schedule aimed at a Keeper
    that [caller] may not read privately is left out. Only the
    latest wake of the current instance of each non-cancelled schedule can
    qualify. A confirmed failed Keeper turn takes precedence over dispatch
    failure or interruption. Missing, unreadable, conflicting or quarantined
    reaction evidence cannot establish a failed turn. A schedule store that
    cannot be read answers [status=unknown]. This reads the schedule store once
    and each owner's ledger once. The HTTP route owns worker dispatch. *)
