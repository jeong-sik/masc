(** Present one verified radio clock report. Neither rendering contains
    the log's segment titles, identifiers or raw channel state. *)

val text : Radio_clock_report.t -> string
(** Human-readable summary with UTC timestamps and original line numbers. *)

val json : Radio_clock_report.t -> string
(** Compact JSON with per-channel spans, rule counts and findings. *)
