(** File inspector: a read-only rich view of one Keeper workspace file, opened
    from a Keeper tool-call row at the line the call touched.

    Dispatches across syntax-highlighted source code ({!Masc_tui_ui.Code_lexer}),
    collapsible JSON trees ({!Masc_tui_ui.Json_tree}), unified diffs
    ({!Masc_tui_ui.Diff}), Markdown ({!Masc_tui_ui.Markdown}), alphaTex tabs
    ({!Masc_tui_ui.Alphatex}), and binary media metadata cards. *)

type peek_mode = Masc_tui_ui.File_peek_mode.t =
  | Peek_code of Masc_tui_ui.Code_lexer.language option
  | Peek_json of Yojson.Safe.t
  | Peek_diff of Masc_tui_ui.Diff.numbered list
  | Peek_markdown
  | Peek_alphatex
  | Peek_media of { kind_label : string }

val classify_peek : line:int -> path:string -> content:string -> peek_mode
(** Pure classifier mapping [(path, content)] (and the 1-based target
    [line]) to its closed {!peek_mode}. *)

val render :
  peek:Masc_tui_core.Nav.file_peek ->
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  Masc_tui_term.Cell_grid.t ->
  unit
