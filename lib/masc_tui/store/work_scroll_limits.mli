(** How far a detail pane of Work can scroll. *)

open Masc_tui_core
open Masc_tui_protocol

(** {1 One Goal, Task or verification on the whole screen} *)

val goal_dive_layout : Model.t -> Wire_goals.goal -> Goal_dive_layout.t

val goal_dive_criteria_max_scroll : Model.t -> Wire_goals.goal -> int

val scroll_goal_dive_criteria : delta:int -> Model.t -> Wire_goals.goal -> Model.t

val task_dive_description_max_scroll : Model.t -> Wire_tasks.task -> int

val task_dive_verification_max_scroll : Model.t -> Wire_tasks.task -> int

val verification_dive_max_scroll :
  Model.t -> Wire_verification.verification_request -> int

val raw_json_dive_max_scroll : Model.t -> Work_dive_panes.subject -> int

(** {1 A pane of a tab} *)

val raw_json_max_scroll :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Work_dive_panes.subject -> int
(** Of its raw JSON in a card with this rect. *)

val hidden_verif_toast_msg : Model.t -> Say.t

val work_detail_max_scroll : Model.t -> int
(** How far the detail of the Work workspace scrolls, by its active tab. *)
