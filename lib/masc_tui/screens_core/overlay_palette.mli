(** Palette ({!Masc_tui_core.Nav.Palette}): the command and entity palette,
    and the keeper switcher, the runtime and model picker and the Discord
    reply picker that share its card. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val palette_modal_rect : rect:Rect.t -> Rect.t
(** The palette card's rectangle, centred in [rect]. Its width is two thirds
    of [rect]'s, raised to 74 columns and capped at 104, then capped at
    [rect]'s width less two. Its height is [rect]'s less two rows, at most
    22. Neither goes below zero. *)

val render_palette :
  Cell_grid.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  unit
(** Draws the card for the model's palette mode in {!palette_modal_rect} of
    [rect]. From the top the card holds the query line, a line naming the
    command, keeper and model modes, a rule, and the mode's rows, scrolled to
    keep the selected row in view. The command palette puts its rows under
    section headings. The Discord reply picker has no mode line, and neither
    has a card whose inside is under four rows tall. Where the rows would go,
    a mode with none to show gets one line saying so. Draws nothing when that
    rectangle is empty. *)
