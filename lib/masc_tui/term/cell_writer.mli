(** Writes the cells of one grid to a terminal as ANSI. It remembers what the
    terminal is set to after the bytes so far, so a cell sends only what
    changes: the cursor position, a color, an attribute or a link. *)

type t

val create :
  color_depth:Color.depth ->
  braille_safe:bool ->
  hyperlinks:bool ->
  Buffer.t ->
  Cell_grid.t ->
  t
(** The terminal has to start at the default style, as {!finish} leaves it. The
    cursor may be anywhere. *)

val print_run : t -> row:int -> first:int -> last:int -> unit
(** Prints the cells from column [first] to column [last]. *)

val blank_from : t -> row:int -> int
(** The column from which [row] is blank to its end, or the width of the grid.
    A cell is blank when an erased cell looks the same. *)

val clear_from : t -> row:int -> int -> unit
(** Erases [row] from the given column to its end, which takes three bytes. The
    cells there have to be blank ({!blank_from}). *)

val runs : t -> int
(** How many times cells were printed or erased. *)

val finish : t -> unit
(** Ends an open link and goes back to the default style. *)

val add_cursor_position : Buffer.t -> row:int -> col:int -> unit
(** CUP. Both count from zero. *)
