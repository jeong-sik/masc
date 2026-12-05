(** Draws the overlay the model has open: one modal or drawer over the screen.
    {!Masc_tui_core.Nav.overlay} lists the kinds. *)

val render :
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  Masc_tui_term.Cell_grid.t ->
  unit
(** Draws the overlay in [model.nav.overlay] into [rect] by calling that
    kind's module. Draws nothing when [model.nav.overlay = None] or [rect] is
    empty. Dimming the canvas behind the overlay is the caller's job;
    {!Chrome.render_frame} does it before it invokes its [render_overlay]
    callback, which the TUI binary binds to this function. *)
