(** Pure per-scope reduction of provider usage observations. *)

open Runtime_provider_usage_types

type t

type apply_result = No_change | Ordering_only | Accepted of report

val empty : t
val report_shape : source -> report_shape

val apply_report : observed_at:float -> report -> t -> t * apply_result
(** [Ordering_only] retains a Claude overage retraction that removed no row
    for in-process ordering without reporting a scope or calling the sink.
    [Accepted] carries the report for the durable sink. Complete empty reports
    are accepted and retain their timestamp.
    Accepted windows retain input order; the first duplicate key wins. *)

val recorded_windows : t -> recorded list
(** The immutable snapshot's windows, ordered by limit id and kind. *)

val newest_snapshot : source -> t -> recorded list
(** The windows of the newest complete report of this source, without the
    spent limits kept for a model group that the report leaves out. Empty for
    a source of sparse updates. *)

val state : t -> scope_state
(** Windows are ordered by limit id and kind. Equal latest complete snapshot
    timestamps promise no precedence between reporting sources. *)
