(** Calls, failures and latency of the tools over a window: the strip, the chart and the table. *)

val draw :
  table_focused:bool ->
  grid:Masc_tui_term.Cell_grid.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  observed_at:Masc_tui_core.Clock.Mono.t ->
  rect:Masc_tui_core.Rect.t ->
  theme:Masc_tui_core.Theme.t ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  model:Masc_tui_store.Model.t ->
  summary:Masc_tui_protocol.Wire_tool_series.summary ->
  unit
