(** Lines of a detail pane: wrapping, and JSON found inside text. *)

open Masc_tui_core

type line_tone =
  | Line_plain
  | Line_selected
  | Line_section
  | Line_ok
  | Line_warn
  | Line_error
  | Line_accent

type styled_line = {
  tone : line_tone;
  text : string;
  (** [Line_section] carries the title. The renderer supplies the rule. *)
}

val extract_embedded_json : string -> (string option * Yojson.Safe.t) option
(** The JSON object or array [text] is or ends with, and the words in front of it,
    as in ["HTTP 500: {\"error\":...}"]. [None] for a text without one, for a text
    over 256 KiB, and after eight places that only looked like its start. *)

val rows_max_scroll : Rect.t -> int -> int
(** How far that many rows scroll in the rect; 0 when it is empty. *)

val markdown_max_scroll :
  theme:Theme.t -> width:int -> height:int ->
  ?embeds:Masc_tui_ui.Markdown.embed list -> string -> int
(** How far [text], rendered as Markdown at [width], scrolls in [height] rows;
    0 when either is not positive. *)

val ops_pad_content : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Rect.t
(** {!ui_pad_content} with no vertical padding. *)

val approval_lines :
  key:string -> width:int -> string -> Masc_tui_ui.Json_tree.line list
(** The rows of the input of a held call, for the screen that draws them and the
    one that measures their scroll. Nothing is folded, and a string longer than
    its row goes on in the next ones, for a person approves what these rows say.
    The text is masked by {!Approval_input.masked_json}. *)

val wrap_lines : width:int -> string -> string list

val wrap_prefixed_lines : width:int -> prefix:string -> string -> string list

val styled_line : ?tone:line_tone -> string -> styled_line
