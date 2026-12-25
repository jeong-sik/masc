(** The cells that differ between the grid a terminal shows and the next one.
    Both have the same size. *)

type t

val between : shown:Cell_grid.t -> next:Cell_grid.t -> t

val next_change : t -> int -> int
(** The first cell at or after the given one that differs, or [-1]. Cells count
    from zero, row after row. *)

val mark_row : t -> marks:bool array -> row:int -> first:int -> int
(** Marks the columns of [row] that have to be printed and returns how many
    cells differ. [first] is the first column that differs. A wide glyph is
    marked whole when one of its two cells differs. [marks] has one element for
    each column. *)
