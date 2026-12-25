(** Moves between the Runtime tabs: selection, filter, scroll, and invalidation. *)

open Masc_tui_core
open Masc_tui_keymap

val cycle_tools_subview : Runtime_state.t -> Runtime_state.t

val cycle_tab : Keymap.cycle_dir -> Runtime_state.t -> Runtime_state.t

val move_selection :
  ?pane_index:int ->
  ?viewport_rows:int ->
  max_detail_scroll:int Lazy.t ->
  delta:int ->
  Runtime_state.t ->
  Runtime_state.t
(** [max_detail_scroll] is where the pane that scrolls ends, measured from how
    it is drawn: the detail, or a list that has no row to select. Only a move
    that scrolls it asks for it. *)

val set_filter : string -> Runtime_state.t -> Runtime_state.t

val mark_stale_all : now:Clock.Mono.t -> Runtime_state.t -> Runtime_state.t

val cycle_prompts_presets_section : ?delta:int -> Runtime_state.t -> Runtime_state.t
