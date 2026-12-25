(** The selected log or event in full, in its card. *)

val draw :
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  grid:Masc_tui_term.Cell_grid.t ->
  rect:Masc_tui_core.Rect.t ->
  theme:Masc_tui_core.Theme.t ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  Masc_tui_store.Infra_store.timeline_entry option ->
  unit
