(** Structured HTML DOM renderer built directly on {!Markup_document.parse_html}
    and painted onto {!Masc_tui_term.Cell_grid.t} with zero raw ANSI sequences.

    Strips non-content markup ([head], [script], [style], [template], [iframe],
    [object], [embed], [noscript], [hidden], [aria-hidden="true"]), renders
    headings H1-H6, CJK-safe wrapped paragraphs, dimmed preformatted code
    blocks, nested bullets, aligned tables with bold headers, inline link URLs,
    embedded image badges, and canonical workspace media inline image anchors
    for {!Masc_tui_term.Cell_grid.register_document_image_part}. *)

module Rect = Masc_tui_core.Rect
module Say = Masc_tui_core.Say
module Theme = Masc_tui_core.Theme
module Style = Masc_tui_term.Style
module Cell_grid = Masc_tui_term.Cell_grid

type image_source =
  | Embedded_data of { mime : string; bytes_len : int }
  | Embedded_svg of string
  | Workspace_media of { path : string }
  | Unavailable of string

type image = {
  label : string;
  source : image_source;
}

type cell = {
  text : string;
  heading : bool;
}

type block =
  | Paragraph of string
  | Heading of int * string
  | Preformatted of string
  | List_item of int * string
  | List_continuation of int * string
  | Table of cell list list
  | Image of image

type document = {
  blocks : block list;
  images : image list;
}

type workspace_image_anchor = {
  path : string;
  start_line : int;
  rows : int;
}
(** Layout position of a rendered {!Workspace_media} image inside
    {!render_lines} output, carrying its canonical workspace path, 0-based
    first slot row, and reserved terminal row count. *)

type rendered_line = {
  text : string;
  style : Style.t;
  is_search_match : bool;
  image_part : Cell_grid.document_image_part option;
}

val default_workspace_image_rows : int
(** Default terminal row height reserved for each inline workspace image
    (6 rows, matching Wiki and Board inline image slots). *)

val min_workspace_image_width : int
(** Minimum viewport width in terminal columns (16) required to reserve inline
    workspace image rows. Narrower viewports render only the badge line. *)

val equal_image_source : image_source -> image_source -> bool

val normalize_workspace_media_src : string -> string option
(** Strictly parse and normalize a workspace [<img src>] value using pure
    character validation (zero regex or heuristic matching).

    Accepts canonical workspace attachment and media paths only:
    - [/api/v1/attachments/att_<64 lowercase hex>] (optional safe query params
      such as [?max_px=<positive int>], [?format=png], [?download=...],
      [?poster=...] are validated and stripped to the canonical base path)
    - [/api/v1/media/<64 lowercase hex>]
    - [/api/v1/media/att_<64 lowercase hex>]
    - Relative [./api/v1/...] or [api/v1/...] normalized to [/api/v1/...]

    Fails closed ([None]) on external URLs ([http://], [https://], [//]),
    [..] path traversal, uppercase or non-64-char hex, extra path segments,
    unknown or malformed query parameters, control/whitespace bytes, or empty
    input. *)

val parse_image_source : string -> image_source
(** Parse an [<img src="...">] attribute value into {!image_source}. Empty
    values return [Unavailable "image has no source"]; [data:...] URIs parse
    into [Embedded_data]; valid workspace media paths parse into
    [Workspace_media]; all other sources fail closed as
    [Unavailable "external image source; use open in browser"]. *)

val project : string -> document
(** Parse HTML source via {!Markup_document.parse_html} into clean structural
    blocks and collected embedded/workspace images. *)

val render_lines :
  theme:Theme.t ->
  width:int ->
  lang:Say.lang ->
  ?search_query:string ->
  ?image_rows:int ->
  string ->
  rendered_line list
(** Project HTML source into CJK-safe wrapped terminal lines of at most [width]
    cells, tagging lines matching [search_query] (case-insensitive) and
    attaching {!Cell_grid.document_image_part} slots for {!Workspace_media}
    images when [width >= min_workspace_image_width] and [image_rows > 0]. *)

val workspace_image_anchors : rendered_line list -> workspace_image_anchor list
(** Extract the 0-based line range [(start_line, rows)] and canonical
    workspace path of every inline {!Workspace_media} image embedded in
    {!render_lines} output, in document order. *)

val search_match_lines :
  theme:Theme.t ->
  width:int ->
  lang:Say.lang ->
  ?image_rows:int ->
  query:string ->
  string ->
  int list
(** 0-based line indices matching [query] in {!render_lines}. *)

val draw_line :
  Cell_grid.t ->
  rect:Rect.t ->
  ?style_override:Style.t ->
  rendered_line ->
  unit
(** Paint a single rendered HTML line onto [Cell_grid.t] and register its
    inline {!Cell_grid.document_image_part} when present. *)

val draw :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  lang:Say.lang ->
  ?scroll:int ->
  ?clamp_scroll:bool ->
  ?search_query:string ->
  ?active_match_line:int ->
  ?image_rows:int ->
  string ->
  int
(** Paint structured HTML directly onto [Cell_grid.t], registering inline
    workspace image placements inside [rect], and return total rendered line
    count. Set [~clamp_scroll:false] when a caller scrolls past the HTML body
    into trailing content (such as revision history). *)
