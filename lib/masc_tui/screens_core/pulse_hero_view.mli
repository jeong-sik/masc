(** The band of four headline numbers across the top of Pulse. *)

val render_kpi_hero_band :
  Masc_tui_term.Cell_grid.t ->
  rect:Masc_tui_core.Rect.t ->
  theme:Masc_tui_core.Theme.t ->
  model:Masc_tui_store.Model.t ->
  groups:Masc_tui_protocol.Keeper_companies.company_group list ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  unit
