
(** How old the newest row of a tool-call source may be. *)

val tool_call_freshness_slo_s : float
(** Five minutes. A tool-call source whose newest row is older than this is
    reported as stale, in the per-Keeper tool statistics and tool calls. *)
