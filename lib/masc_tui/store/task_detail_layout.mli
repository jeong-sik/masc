(** Which rows of the Task detail card hold what, from the top down.

    The card draws from this and its scroll ends by it. *)

open Masc_tui_core
open Masc_tui_protocol

type fact =
  | Started
  | Goal_link
  | Awaiting_verification of { verification_id : string; submitted_at : string }
  | Completed of { completed_at : string; notes : string option }
  | Evidence of {
      request : Wire_verification.verification_request option;
      notice : Say.t option;
          (** What is wrong with the verification read, or that a Task awaiting
              verification has no request in it. *)
    }

type section

type description = {
  heading : Rect.t;  (** Empty when the card is too short for one. *)
  body : Rect.t;
  sections : section list;
}

type t = {
  content : Rect.t;
  title : Rect.t;  (** Empty when the card is too short for the band. *)
  facts : (Rect.t * fact) list;  (** One row each, as many as fit. *)
  description : description option;
  below : Rect.t;
      (** What a short description leaves is for the Task's context. *)
}

val criteria : Wire_tasks.task -> Wire_tasks.task_contract option
(** Only a contract with at least one requirement contributes to the card. *)

val has_description : Wire_tasks.task -> bool
(** A task with criteria has content to inspect even without a description. *)

val description_for : lang:Say.lang -> Wire_tasks.task -> Rect.t -> description option
(** The scrollable requirements and description shared by the detail card and Dive. *)

val description_lines : theme:Theme.t -> description -> Masc_tui_ui.Markdown.rendered_line list
(** Literal requirements and Markdown description, wrapped together for the card. *)

val description_max_scroll : theme:Theme.t -> description option -> int

val of_task :
  lang:Say.lang ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  Rect.t ->
  Work_store.t ->
  Wire_tasks.task ->
  t
(** The rect is the inside of the card. *)

val max_scroll : theme:Theme.t -> t -> int
