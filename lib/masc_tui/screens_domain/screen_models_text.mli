(** A line of the Models screen: pieces of text next to each other, and what
    stands at its right end. *)

open Masc_tui_core
open Masc_tui_term

type ink =
  | Title  (** The name of a thing. *)
  | Bright  (** What matters right now. *)
  | Plain
  | Soft
  | Faint
  | Accent  (** What answers now, and what is chosen. *)
  | Good
  | Resting
  | Bad

type piece

val text : ink -> string -> piece

val spaced : ink -> string -> piece
(** Keeps its spaces. {!text} makes one of several, and none at an end. *)

val link : ink -> string -> piece
(** The address of a page. The terminal opens the whole of it, however little
    of it there is room for. *)

val cell : ink -> int -> string -> piece
(** Exactly this wide: cut with an ellipsis, or filled up with spaces. *)

val number : ink -> int -> string -> piece
(** Exactly this wide, against the right side. *)

val gap : int -> piece

val then_ : piece
(** The mark between two things that are said next to each other. *)

val dot : Masc_tui_store.Models_standing.tone -> piece
val bar : ink -> int -> float -> piece list
(** A bar this wide, filled up to a part of 1. *)

val caret : piece
(** Where the next letter goes. *)

val width : piece list -> int

type t = {
  left : piece list;
  right : piece list;
      (** Left out from its front when the line is too narrow for it. *)
}

val line : ?right:piece list -> piece list -> t
val fits : width:int -> t -> bool
(** Nothing of it is cut at this width. *)

val wrap : width:int -> string -> string list
(** Between words. *)

val with_ellipsis : width:int -> string -> string

val cut_off : int -> ('a -> 'a) -> 'a list -> 'a list
(** So many of these lines. When others follow, the last one is changed to show
    it. *)

val whole_sentences :
  ?left_out:(int -> string) -> int -> width:int -> string list -> string list
(** In so many lines: every sentence from the first one on that fits whole, and
    after them what [left_out] says of the number that does not. When not even the
    first fits, its last line ends in an ellipsis. *)

val paint : Cell_grid.t -> rect:Rect.t -> theme:Theme.t -> bg:Theme.rgb -> t -> unit
(** On the first row of [rect]. *)
