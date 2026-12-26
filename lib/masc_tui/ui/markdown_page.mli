(** The rows drawn so far, and what each new one begins with: the rails of the
    quotes, lists and fences around it. *)

module Color = Masc_tui_term.Color
module Style = Masc_tui_term.Style
module Theme = Masc_tui_core.Theme

type t = private {
  source : Markdown_source.t;
  theme : Theme.t;
  width : int;
  osc8 : bool;
  embeds : Markdown_inline.embed list;
  bg : Color.t;
  mutable rev_rows : Markdown_line.t list;
  mutable height : int;
}

type layout

val create :
  source:Markdown_source.t ->
  theme:Theme.t ->
  width:int ->
  osc8:bool ->
  embeds:Markdown_inline.embed list ->
  base:Style.t ->
  t * layout
(** A blank page, and the layout of text that nothing is around. *)

val lines : t -> Markdown_line.t list
(** At least one. *)

(** {1 What is around a text} *)

val base : layout -> Style.t
val with_base : Style.t -> layout -> layout

val inset :
  t -> layout -> first:Markdown_line.span -> rest:Markdown_line.span -> layout
(** Begin the next row with [first] and the ones below it with [rest]. *)

val prefix : t -> layout -> Markdown_line.span list
(** What the next row begins with. The outer parts are left out where they would
    leave less than {!Markdown_line.least_width} columns for the text. *)

val room : t -> layout -> int
(** The columns beside what every later row begins with. *)

(** {1 Drawing} *)

val push : t -> Markdown_line.t list -> unit

val wrap : t -> layout -> Markdown_line.span list -> Markdown_line.t list
val rows : t -> layout -> Markdown_line.span list list -> unit
val inline_rows : t -> base:Style.t -> Cmarkit.Inline.t -> Markdown_line.span list list
val inline : t -> layout -> Cmarkit.Inline.t -> unit

val hairline : t -> Style.t
val rule : t -> layout -> int -> unit
(** A line of at most this many columns. *)

val cover :
  t -> layout -> Masc_tui_term.Cell_grid.document_image -> from:int -> unit
(** The image lies over the rows from height [from] to here. *)

val reserve :
  t ->
  layout ->
  Masc_tui_term.Cell_grid.document_image ->
  rows:int ->
  Markdown_line.span ->
  unit
(** Rows for an image to cover. The span shows in the first until it does. *)
