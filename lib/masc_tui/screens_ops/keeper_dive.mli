(** A Keeper's detail: the preview header and the tab in front, shared between
    full-width Focus Mode ([model.nav.zoomed = true]) and the detail pane of
    [Screen_keepers] beside the list. *)

val render_tabs_body :
  ?history_rows:Keeper_history_rows.History_rows.t ->
  embedded:bool ->
  name:string ->
  tab:Masc_tui_core.Nav.keeper_tab ->
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  Masc_tui_term.Cell_grid.t ->
  unit
(** [~history_rows] keeps the chat history rows from one call to the next.
    Without it every call lays the history out again and draws the same. *)
