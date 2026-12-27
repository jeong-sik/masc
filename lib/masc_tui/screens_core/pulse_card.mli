(** What the companies, goals and Board cards of the Pulse screen draw alike. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_store

val has_keys : Model.t -> Model.pulse_pane -> bool
(** Whether the keys go to this card. *)

val put : Cell_grid.t -> clip:Rect.t -> x:int -> w:int -> style:Style.t -> string -> unit
(** Text on the first row of [clip], cut to [w] cells. *)

(** The one line a card shows in place of its rows. *)
type notice =
  | Quiet of string  (** Not read yet, or nothing to show. *)
  | Broken of string  (** It could not be read. *)

val marked : Model.t -> Glyph.t -> ko:string -> en:string -> string
(** The text in the language of the screen, after the glyph. *)

val put_notice : Cell_grid.t -> area:Rect.t -> theme:Theme.t -> notice -> unit

type row = {
  clip : Rect.t;  (** The whole width of the card. *)
  bg : Color.t;
  focused : bool;  (** It is the chosen row, and its card has the keys. *)
}

val row :
  Cell_grid.t ->
  inner:Rect.t ->
  theme:Theme.t ->
  y:int ->
  chosen:bool ->
  has_keys:bool ->
  row
(** Start a row of a list. The chosen one is filled and has a rail on its left,
    dimmer while another card has the keys. *)

val first_shown : total:int -> room:int -> chosen:int -> int
(** The first of [total] items to draw when [room] fit, so that the chosen one
    is among them. *)
