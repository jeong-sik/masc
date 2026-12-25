(** The server logs and the events of the Activity & Logs tab, one line each. *)

val draw :
  model:Masc_tui_store.Model.t ->
  grid:Masc_tui_term.Cell_grid.t ->
  rect:Masc_tui_core.Rect.t ->
  theme:Masc_tui_core.Theme.t ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  focused:bool ->
  selected:int ->
  Masc_tui_store.Infra_store.timeline_entry array ->
  unit
(** Only the lines that fit are built. *)
