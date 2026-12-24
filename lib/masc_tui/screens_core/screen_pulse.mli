(** Workspace [[1] Pulse]: the headline numbers, the one-line runtime strip,
    Needs Attention, the autonomous companies, Goals and verification, and the
    Board threads, laid out for Wide, Standard and Compact widths. *)

val render :
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  Masc_tui_term.Cell_grid.t ->
  unit
