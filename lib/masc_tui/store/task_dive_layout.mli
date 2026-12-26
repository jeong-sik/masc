(** Which rows of a zoomed Task hold what, from the top down.

    The card draws from this, its keys scroll by it and the mouse finds its two
    parts by it. *)

open Masc_tui_core
open Masc_tui_protocol

type verification = {
  request : Wire_verification.verification_request;
      (** Display only. Requirements already shown on the task are omitted. *)
  area : Rect.t;  (** All of the rows below. *)
  notices : Rect.t;  (** What is wrong with the verification read. *)
  heading : Rect.t;
  checklist : Rect.t;
  diff : Rect.t;
}

type t = {
  title : Rect.t;
  stepper : Rect.t;
  assignee : Rect.t;
  started : Rect.t;
  goal : Rect.t;
  description : Task_detail_layout.description option;
  verification : verification option;
  notices : Rect.t;  (** The same notices, when the Task has no request. *)
  keys : Rect.t;
}

val of_task :
  lang:Say.lang ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  Rect.t ->
  Work_store.t ->
  Wire_tasks.task ->
  t
(** The rect is the inside of the card. *)

val description_max_scroll : theme:Theme.t -> t -> int

val verification_max_scroll : lang:Say.lang -> t -> int
(** The checklist and the rejection scroll together, so the longer one decides. *)
