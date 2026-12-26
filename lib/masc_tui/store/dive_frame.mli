(** What the card of a zoomed Goal, Task or verification has around its parts:
    a band with its title over them and a row of keys under them. *)

open Masc_tui_core

type t = {
  title : Rect.t;
      (** As wide as the card, for the band pads its own text. Empty on a short
          card. *)
  body : Rect.t;
  keys : Rect.t;  (** Empty when the parts need the row. *)
}

val make :
  bp:Masc_tui_ui.Layout.breakpoint -> title_rows:int -> spaced:bool -> Rect.t -> t
(** The rect is the inside of the card. [spaced] leaves a row free under the
    band when the card is tall enough. *)
