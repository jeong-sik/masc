(** The strokes that charts are made of, drawn straight into the cells. *)

open Masc_tui_core
open Masc_tui_term
open Chart_spec

(** What the terminal can draw a plot with: 2 by 4 dots in a cell, 4 steps of a
    block, or plain letters. *)
type tier = Braille | Blocks | Ascii

val tier_of : Presenter.capabilities -> tier

type growth =
  | Up  (** From the bottom row. *)
  | Down  (** From the top row, for the lower plot of a mirrored pair. *)

val area :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  bg:Color.t ->
  tier:tier ->
  growth:growth ->
  ceiling:float ->
  Series.t ->
  unit
(** The samples as a filled curve over all of [rect]. *)

val sparkline :
  ?clip:Rect.t ->
  Cell_grid.t ->
  x:int ->
  y:int ->
  width:int ->
  theme:Theme.t ->
  bg:Color.t ->
  unicode:bool ->
  gradient:Gradient.t ->
  Series.sample array ->
  int
(** One row up to the highest of the samples. Returns the columns drawn. *)

val ratio_bar :
  ?clip:Rect.t ->
  Cell_grid.t ->
  x:int ->
  y:int ->
  width:int ->
  theme:Theme.t ->
  bg:Color.t ->
  unicode:bool ->
  gradient:Gradient.t ->
  ratio:float ->
  int
(** One row filled to [ratio], with a track for the rest. Anything above 0 fills
    at least an eighth of a cell. Returns the columns drawn. *)

val shares : width:int -> float list -> int list
(** [width] cells by weight. Each weight above 0 gets a cell while there are
    enough of them. *)

type run = string * Style.t

val runs : Cell_grid.t -> clip:Rect.t -> x:int -> y:int -> run list -> int
(** One after another, up to the right edge of [clip]. Returns the columns
    drawn. *)

val header : Cell_grid.t -> rect:Rect.t -> left:run list -> right:run list -> unit
(** The first row of [rect]. The right side keeps its place; the left side is
    cut short for it, unless that leaves the left side almost nothing. *)

val axis_label :
  Cell_grid.t -> rect:Rect.t -> y:int -> w:int -> theme:Theme.t -> bg:Color.t -> string -> unit
(** At the right end of the [w] columns before the plot. *)

val ticks :
  Cell_grid.t ->
  clip:Rect.t ->
  x:int ->
  y:int ->
  cols:int ->
  theme:Theme.t ->
  bg:Color.t ->
  string * string * string ->
  unit
(** The start, the middle and the end of a window. The middle goes first when
    there is no room, then the end. *)

val no_data :
  Cell_grid.t -> rect:Rect.t -> theme:Theme.t -> bg:Color.t -> lang:Say.lang -> loading:bool -> unit
(** In place of a plot. *)
