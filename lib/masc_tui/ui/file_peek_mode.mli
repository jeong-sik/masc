(** Pure classification and rendered-row scroll bounds for File Peek.

    Shared between [Masc_tui_store.Update_nav_move.dive_max_scroll] and
    [Masc_tui_screens_domain.Screen_file_peek.render] so keyboard scrolling and
    rendering always agree on rendered row count and 1:1 target-line fidelity. *)

module Theme = Masc_tui_core.Theme

type t =
  | Peek_code of Code_lexer.language option
  | Peek_json of Yojson.Safe.t
  | Peek_diff of Diff.numbered list
  | Peek_markdown
  | Peek_alphatex
  | Peek_media of { kind_label : string }

val classify : line:int -> path:string -> content:string -> t
(** Classify [(path, content)] into its closed peek mode.

    When [line > 1] (opened from a tool call targeting a specific source line),
    non-1:1 rich renderers (JSON tree, Markdown, Diff, alphaTex) stay in
    [Peek_code] so source line numbering, initial scroll offset, and target-line
    highlighting remain exact 1:1. Binary media extensions always return
    [Peek_media]. *)

val can_wrap_source : t -> bool
(** Text formats can switch to wrapped source. Binary media keeps its summary. *)

val badge : t -> string
(** Short uppercase mode label shown in the File Peek header. *)

val rendered_row_count :
  theme:Theme.t -> width:int -> mode:t -> content:string -> int
(** Exact number of rows painted by File Peek for [mode] at viewport column
    [width]. *)

val max_scroll :
  theme:Theme.t ->
  width:int ->
  height:int ->
  path:string ->
  line:int ->
  content:string ->
  int
(** Exact vertical scroll upper bound for [Nav.File_inspector] at viewport
    [(width, height)] (the content area below the 1-row File Peek header). *)
