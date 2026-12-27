(** Which rows of a zoomed Goal hold what, from the top down.

    The card draws from this, its keys scroll by it and the mouse finds its two
    lists by it. *)

open Masc_tui_core
open Masc_tui_protocol

type tasks = {
  tasks_heading : Rect.t;
  task_rows : Rect.t;
}

type verifications = {
  verifications_heading : Rect.t;
  notices : Rect.t;  (** What is wrong with the verification read. *)
  verification_rows : Rect.t;
  checklist : Rect.t;  (** Of the selected one. So is [diff]. *)
  diff : Rect.t;
}

type t = {
  title : Rect.t;
  subtitle : string option;
      (** The last review, or the revision of the criterion. *)
  stepper : Rect.t;
  criteria : Rect.t;
  criteria_content : Goal_detail_layout.criteria_content;
  tasks : tasks;
  verifications : verifications;
  keys : Rect.t;
}

val of_goal :
  bp:Masc_tui_ui.Layout.breakpoint ->
  lang:Say.lang ->
  Rect.t ->
  Work_store.t ->
  Wire_goals.goal ->
  t
(** The rect is the inside of the card. *)

val criteria_max_scroll : theme:Theme.t -> t -> int
