(** The schedules whose newest wake failed, for the Inbox. *)

val to_json : Workspace.config -> Yojson.Safe.t
(** [GET /api/v1/dashboard/scheduled-automation/failures]: every failed
    schedule, in the order of the schedule list ({!Schedule_page}). Only the
    latest wake of the current instance of each non-cancelled schedule can
    qualify. A confirmed failed Keeper turn takes precedence over dispatch
    failure or interruption. Missing, unreadable, conflicting or quarantined
    reaction evidence cannot establish a failed turn. A schedule store that
    cannot be read answers [status=unknown]. This reads the schedule store once
    and each owner's ledger once. The HTTP route owns worker dispatch. *)
