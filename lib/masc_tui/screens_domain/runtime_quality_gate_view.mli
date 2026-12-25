(** Tools & Usage tab, "Quality · Gate · Waiting": tool quality on the left, what the gate decided and what a Keeper waits for on the right. *)

val render :
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  panes:Masc_tui_store.Pane_split.t ->
  theme:Masc_tui_core.Theme.t ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  Masc_tui_term.Cell_grid.t ->
  unit
