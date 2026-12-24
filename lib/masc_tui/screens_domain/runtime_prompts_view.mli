(** Tools & Usage tab, "Prompts · Presets · Params": the list of a section on the left, the selected row on the right. *)

val render :
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  theme:Masc_tui_core.Theme.t ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  Masc_tui_term.Cell_grid.t ->
  unit
