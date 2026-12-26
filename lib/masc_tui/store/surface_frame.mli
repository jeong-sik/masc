(** How many rows and columns the surface in front has. *)

open Masc_tui_core

val estimated_viewport_rows : Model.t -> int
(** An estimate of the rows the workspace shows, from the viewport rows and the
    open tab; at least 4. *)

val overlay_rect : Model.t -> Rect.t
(** Where an overlay is drawn: under the top rail and over the footer, a row
    each. *)

val ui_bp : Model.t -> Masc_tui_ui.Layout.breakpoint
(** The layout breakpoint of the viewport. *)

val ui_body_rect : Model.t -> Rect.t
(** The inner body as a rect at the origin. *)

val ui_card_inner : Rect.t -> Rect.t
(** A rect without a one-cell border; empty when the rect is under two cells
    wide or high. *)

val table_rows :
  bp:Masc_tui_ui.Layout.breakpoint ->
  Rect.t ->
  Masc_tui_ui.Table.column list ->
  int
(** How many rows of data a table of these columns shows in the rect. *)

val ui_pad_content :
  bp:Masc_tui_ui.Layout.breakpoint -> ?pad_y:int -> Rect.t -> Rect.t
(** A card's content rect: the horizontal padding for [bp] and the rect's
    width, and [pad_y] of vertical padding (default 0). *)
