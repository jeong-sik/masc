(** Tools & Usage tab: the sub-view bar, the catalog tree and the tools and skills of a Keeper. *)

val render :
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  theme:Masc_tui_core.Theme.t ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  Masc_tui_term.Cell_grid.t ->
  unit
