(** Draws the overlay the model has open: one modal or drawer over the screen.
    {!Masc_tui_core.Nav.overlay} lists the kinds. *)

val palette_modal_rect :
  rect:Masc_tui_core.Rect.t -> Masc_tui_core.Rect.t
(** Compute the centered [Ctrl+K] Palette modal rectangle ([min 74 cols] when
    viewport allows, [max 22 rows]). *)

val render :
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  Masc_tui_term.Cell_grid.t ->
  unit
(** Render the active overlay in [model.nav.overlay] over a dimmed canvas
    backdrop (no-op when [model.nav.overlay = None]). *)
