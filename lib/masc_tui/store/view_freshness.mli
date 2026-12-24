(** How fresh the view in front is, and whether it is live or read on demand. *)

val active_view_ssot_mode : Model.t -> Model.view_ssot_mode
(** Honest per-view SSOT telemetry provenance derived purely from [(m.nav,
    m.freshness)] and the active surface's primary {!Observed.t} timestamp. *)
