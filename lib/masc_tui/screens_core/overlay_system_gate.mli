(** System gate overlay ({!Masc_tui_core.Nav.System_gate}).

    Draws the modal for [gate] in a rectangle centred in [rect]. With an image
    open, the media viewer takes {!Masc_tui_store.Image_inspector_model.inspector_modal_rect};
    every other case takes at most 78 columns by 15 rows. Draws nothing when
    that rectangle is empty. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_system_gate :
  Cell_grid.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  gate:Nav.system_gate_kind ->
  unit
