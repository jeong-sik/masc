(** Build a ready catalog for store tests from (name, description, calls, failures). *)
val snapshot :
  observed_at:Masc_tui_core.Clock.Mono.t ->
  (string * string * int * int) list ->
  Masc_tui_protocol.Wire_tool_catalog.tools_dashboard_snapshot
