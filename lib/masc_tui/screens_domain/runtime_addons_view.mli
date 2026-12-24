(** Addons & Browser tab: the add-on instances or the package catalog, and the screen of a running machine. *)

val render :
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  theme:Masc_tui_core.Theme.t ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  Masc_tui_term.Cell_grid.t ->
  unit

val render_machine_stream :
  model:Masc_tui_store.Model.t ->
  view:Masc_tui_store.Runtime_state.machine_view ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  theme:Masc_tui_core.Theme.t ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  Masc_tui_term.Cell_grid.t ->
  unit
(** The screen of the machine whose stream [view] holds. *)
