(** The cells a Mermaid diagram is drawn on.

    Lines merge where they meet: a line that reaches a border turns that
    cell into a junction. Text stays text, and what cannot be shown next to
    it is refused. The first refusal is kept, later writes of text change
    nothing, and {!rows} answers with it. *)

type t

type stroke =
  | Plain of Mermaid_ast.line_style
  | Double
  | Cylinder  (** double sides, single top and bottom *)

(** A cell as [(row, column)]. *)
type cell = int * int

(** The four edges of a box, each inside it. *)
type box = {
  top : int;
  left : int;
  bottom : int;
  right : int;
}

val create : rows:int -> cols:int -> t

val line : t -> stroke -> cell -> cell -> unit
(** A straight run between two cells of one row or one column, both
    included. Raises [Invalid_argument] for any other pair. *)

val frame : t -> stroke -> rounded:bool -> box -> unit
(** The border of a box. [rounded] corners are drawn for a [Plain] stroke. *)

val text : t -> cell -> string list -> unit
(** Texts side by side on one row, the first starting at the cell. They
    cover the lines below them. Refused when a glyph would form across the
    seam between two of them or with what stands beside them. *)

val glyph : t -> cell -> string -> unit
(** One glyph the renderer owns, such as an arrowhead. Drawing the same one
    twice on a cell is drawing it once. *)

val edge_label : t -> cell -> string -> unit
(** The text on an edge. Unlike {!text} it neither covers a line nor lets a
    later line pass under it: either is refused. *)

val rows : t -> (string list, Mermaid_ast.failure) result
(** Top to bottom, without trailing spaces. *)
