(** Styled text on one terminal row, and how longer text is cut into rows. *)

module Style = Masc_tui_term.Style
module Cell_grid = Masc_tui_term.Cell_grid

type span = { text : string; style : Style.t; hyperlink : string option }

type t = {
  spans : span list;
  image_part : Cell_grid.document_image_part option;
}

val span : Style.t -> string -> span
(** Text that links nowhere. *)

val of_spans : span list -> t
val width_of : span list -> int

val pad : width:int -> Style.t -> span list -> span list
(** With blanks of this style up to [width] columns. *)

val least_width : int
(** {!wrap} never wraps narrower than this many columns. *)

val wrap :
  width:int -> prefix:span list -> continuation:span list -> span list -> t list
(** Wrap one logical row of spans to [width] columns on spaces and grapheme
    boundaries. [prefix] opens the first row and [continuation] every later one.
    Leading spaces are kept. *)

val literal : width:int -> base_style:Style.t -> string -> t list
(** Wrap plain text with its line breaks and nothing read as Markdown. *)
