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

val markdown_max_scroll :
  theme:Theme.t -> width:int -> height:int ->
  ?embeds:Masc_tui_ui.Markdown.embed list -> string -> int
(** How far [text], rendered as Markdown at [width], scrolls in [height] rows;
    0 when either is not positive. *)

val ops_pad_content : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Rect.t
(** {!ui_pad_content} with no vertical padding. *)

val split_dive_with_json_store :
  bp:Masc_tui_ui.Layout.breakpoint -> model:Model.t -> show_raw_json:bool ->
  Rect.t -> Rect.t * Rect.t
(** The left and right rects of a dive that can show raw JSON beside its
    content: both when [show_raw_json] and the rect is at least 88 wide, only
    the right one when it is narrower, only the left one without raw JSON. *)

val approval_lines :
  key:string -> string -> Masc_tui_ui.Json_tree.line list
(** The rows of the input of a held call, for the screen that draws them and the
    one that measures their scroll. A text that is no JSON, as a preview the
    server cut, is one row under [key].

    The masks are the server's own for an approval ({!Secret_key_name.mask_json},
    {!Approval_text_mask}, {!Command_secret_mask}), so a command shows with only
    its secrets masked. The masks of other screens ({!Chat_secrets}, the default of
    {!Masc_tui_ui.Json_tree.flatten}) hide what runs: the whole of
    [password_command], and what follows a [Cookie:] header. *)

val extract_embedded_json_store : string -> (string * [> `Assoc of (string * Yojson.Safe.t) list | `List of Yojson.Safe.t list ]) option

val wrap_lines : width:int -> string -> string list

val wrap_prefixed_lines : width:int -> prefix:string -> string -> string list

val styled_line : ?tone:line_tone -> string -> styled_line
