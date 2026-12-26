(** What a Markdown text says, before any of it is drawn: CommonMark with
    tables, strike-through and task lists. *)

module Block = Cmarkit.Block
module Inline = Cmarkit.Inline

type t

val parse : string -> t option
(** [None] when links nest too deep to read within a frame; such a text is shown
    as it was written. *)

val block : t -> Block.t

val lines : t -> Cmarkit.Meta.t -> string list
(** The lines that a node was read from, when the text has a [|] or a [\[]. *)

val plain_text : Inline.t -> string

(** {1 Links and images} *)

val safe_target : string -> bool
(** Whether a target may become a terminal link. *)

val definition : t -> Inline.Link.t -> Cmarkit.Label.def option

val target : t -> Inline.Link.t -> string option
(** Where a link or an image points, as written. *)

val is_referenced : t -> Cmarkit.Link_definition.t -> bool
(** Whether a link of the text uses this definition. *)

val embedded_png : t -> Inline.t -> Masc_tui_term.Graphics.embedded_png option
(** The picture of an image, or of a link around one, that carries its bytes. *)

val standalone_image_targets : string -> string list
(** Where the paragraphs that hold one image and nothing else point, in reading
    order. A callout's first paragraph is not one. *)

(** {1 Blocks} *)

val table_of_paragraph : t -> Cmarkit.Meta.t -> Block.t option
(** The table that a paragraph is when its rows leave out an outer pipe. *)

type callout_kind =
  | Callout_note
  | Callout_tip
  | Callout_important
  | Callout_warning
  | Callout_caution

val callout_marker : string -> callout_kind option
(** GitHub's alert markers, such as ["[!NOTE]"], in any case. *)

type callout = {
  kind : callout_kind;
  first : Inline.t option;  (** the rest of the marker's paragraph *)
  rest : Block.t list;
}

val callout_of_quote : Block.t -> callout option

type fence_kind =
  | Picture of Masc_tui_term.Cell_grid.pele_format
  | Score of { rhythm : bool }
  | Code

type fence = {
  tag : string;
  kind : fence_kind;
  closed : bool;  (** [false] for an indented block, too *)
  body : string list;
}

val fence : Block.Code_block.t -> fence

val alphatex_code_blocks : string -> string list
(** The body of each closed [alphatex] or [atex] fence, in reading order. *)

type heading = { level : int; text : string }

val headings : string -> heading list
(** In reading order, setext headings and those in quotes and lists included. A
    [#] line inside code is not one. *)
