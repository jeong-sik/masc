(** The lines of an inspector: a tool, a skill, an exact run, a file. *)

open Masc_tui_core

val tool_inspector_lines :
  width:int -> theme:Theme.t -> Model.t -> tool_name:string -> Detail_text.styled_line list

val skill_inspector_lines :
  width:int -> Model.t -> reference:string -> Detail_text.styled_line list

val exact_run_inspector_lines :
  width:int -> Model.t -> run_id:string -> Detail_text.styled_line list

val file_peek_display_lines :
  width:int -> wrapped:bool -> string -> (int option * string) list

val artifact_json_wrapped_lines : width:int -> string -> string list

val log_detail_fold_above : int
(** A log's attributes fold when there are more lines than this. *)

val log_detail_visible_tree_lines :
  fold:Model.fold_mode ->
  Masc_tui_ui.Json_tree.line list ->
  Masc_tui_ui.Json_tree.line list * int
