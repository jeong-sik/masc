(** How far each view of a Keeper's Context and Tool calls can scroll. [body_h]
    and [inner_w] are the rows and columns the view draws in. *)

open Masc_tui_core

val exact_input :
  body_h:int -> inner_w:int -> theme:Theme.t -> Keeper_context_store.keeper_state -> int

val prompt_blocks :
  body_pane_h:int ->
  pane:Rect.t ->
  theme:Theme.t ->
  Keeper_context_store.keeper_state ->
  Model.t ->
  int
(** [pane] is where the text goes and [body_pane_h] its rows below the title. *)

val composition : body_h:int -> Keeper_context_store.keeper_state -> int

val input_map : body_h:int -> Keeper_context_store.keeper_state -> int

val response : body_h:int -> inner_w:int -> Keeper_context_store.keeper_state -> int

val tool_call_detail : right_r:Rect.t -> Keeper_context_store.keeper_state -> int
