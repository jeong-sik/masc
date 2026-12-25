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

type description = {
  heading : Rect.t;  (** Empty when the card is too short for one. *)
  body : Rect.t;
  markdown : string;
}

type t = {
  content : Rect.t;
  title : Rect.t;  (** Empty when the card is too short for the band. *)
  facts : (Rect.t * fact) list;  (** One row each, as many as fit. *)
  description : description option;
  below : Rect.t;
      (** What a short description leaves is for the Task's context. *)
}

val of_task :
  bp:Masc_tui_ui.Layout.breakpoint ->
  Rect.t ->
  Work_store.t ->
  Wire_tasks.task ->
  t
(** The rect is the inside of the card. *)

val max_scroll : theme:Theme.t -> t -> int
