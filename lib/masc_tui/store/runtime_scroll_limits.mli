(** How far a detail pane of Runtime can scroll. *)

open Masc_tui_core

val tool_series_buckets_max_scroll :
  bp:Masc_tui_ui.Layout.breakpoint -> model:Model.t -> rect:Rect.t ->
  buckets_n:int -> int
(** How far a table of [buckets_n] tool-series buckets scrolls in [rect]. *)

val runtime_pane_max_scroll : pane_index:int -> Model.t -> int
(** How far pane [pane_index] of the Runtime workspace scrolls: pane 0 by the
    active tab, any other pane as the detail. *)
