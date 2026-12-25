(** The size of the card an inline action is drawn on. The renderer draws it,
    and the store counts with it how far the text on it moves. *)

open Masc_tui_core

val overlay : Model.t -> Rect.t
(** Where overlays are drawn. The frame keeps one row above it and one below. *)

val width : Rect.t -> int
val height : Rect.t -> wanted:int -> int
(** The card inside this overlay, as tall as [wanted] when that fits. *)

val reply_height : Rect.t -> int
(** How tall the card of a [/btw] reply wants to be on this overlay. *)

val pad_x : Rect.t -> int
(** The columns left free on each side inside the border, for this inside. *)

val text : w:int -> h:int -> Rect.t
(** The part of a card of this size that holds text, from the card's corner. *)
