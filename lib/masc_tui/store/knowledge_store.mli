(** Moves between the Knowledge tabs: selection, filter, open documents, and invalidation. *)

open Masc_tui_core
open Masc_tui_keymap

val set_tab : Nav.knowledge_tab -> Knowledge_state.t -> Knowledge_state.t
val cycle_tab : Keymap.cycle_dir -> Knowledge_state.t -> Knowledge_state.t

val move_selection :
  ?pane_index:int ->
  ?viewport_rows:int ->
  ?max_detail_scroll:int ->
  delta:int ->
  Knowledge_state.t ->
  Knowledge_state.t
val set_filter : string -> Knowledge_state.t -> Knowledge_state.t
val mark_stale_all : Knowledge_state.t -> Knowledge_state.t
