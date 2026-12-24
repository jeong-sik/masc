(** How far a detail pane of Work can scroll. *)

open Masc_tui_core
open Masc_tui_protocol

val task_dive_scroll_bounds : Model.t -> Wire_tasks.task -> int * int

val goal_dive_measure_max_scroll : goal_id:string -> Model.t -> int

val scroll_goal_dive_measure : delta:int -> goal_id:string -> Model.t -> Model.t

val hidden_verif_toast_msg : Model.t -> Say.t

val work_detail_max_scroll : Model.t -> int
(** How far the detail of the Work workspace scrolls, by its active tab. *)
