(** Native TUI Studio workbench renderer mounting {!Tui_studio.state} (16-step
    DAW sequencer, 6-string ASCII guitar tab, transport/BPM header, and modal
    command bar) onto {!Masc_tui_term.Cell_grid.t}. *)

val render :
  studio:Tui_studio.state ->
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  Masc_tui_term.Cell_grid.t ->
  unit
