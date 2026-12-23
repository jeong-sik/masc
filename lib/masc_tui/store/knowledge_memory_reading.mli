(** The lines a memory item takes when an operator opens it to read. *)

open Masc_tui_core

val board_comment_reading_rect :
  bp:Masc_tui_ui.Layout.breakpoint -> Knowledge_state.t -> Rect.t -> Rect.t
(** Markdown area inside a Board detail card in [Thread_comments] view. *)

val reading_turn : Knowledge_state.memory_reading_entry -> (string * Memory_turns.t) option
val next_reading_turn : Knowledge_state.t -> Knowledge_state.t
val settle_reading_turn : keeper:string -> turn_ref:string -> Knowledge_state.memory_turn_read -> Knowledge_state.t -> Knowledge_state.t
val memory_reading_matches_scope :
  keeper_opt:string option -> Knowledge_state.memory_reading_entry -> bool

type reading_line_tone =
  | Reading_anchor
  | Reading_primary
  | Reading_structure of { bold : bool }
  | Reading_whisper of { italic : bool }
  | Reading_status of { tone : Theme.status_token; bold : bool }

type reading_line_content =
  | Reading_plain of reading_line_tone * string
  | Reading_markdown of Masc_tui_ui.Markdown.rendered_line

type reading_line = {
  rail : Theme.status_token option;
  content : reading_line_content;
}

val wrap_lines : max_width:int -> string -> string list
(** Word-aware, grapheme-safe UTF-8/CJK multi-line text wrapping. *)

val project_memory_reading_lines :
  theme:Theme.t ->
  width:int ->
  lang:Say.lang ->
  now_unix:float ->
  Knowledge_state.memory_reading_entry ->
  reading_line list
(** Single-SSOT wrapped full-reading line layout shared by
    {!Update_nav_move} scroll bounds and
    [Memory_explorer.render_full_reading]. *)

val world_change_label : lang:Say.lang -> Knowledge_state.memory_diff_item -> string
val memory_change_time : rev:int option -> at:float option -> string

type world_support_change = Support_gained | Support_lost

val world_support_change : Knowledge_state.memory_diff_item -> world_support_change option

val wiki_reading_for : slug:String.t -> Knowledge_state.t -> Knowledge_state.wiki_reading option

val verified_window : Knowledge_state.memory_diff_window -> Masc_tui_protocol.Wire_memory_diff.memory_diff_range -> bool

val memory_diff_item_lines : Knowledge_state.memory_diff_item -> int
