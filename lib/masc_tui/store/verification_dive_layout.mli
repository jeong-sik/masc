(** Which rows of an open verification hold what, from the top down.

    The card draws from this and its scroll ends by it. *)

open Masc_tui_core
open Masc_tui_protocol

type part = {
  heading : Rect.t;
  rows : Rect.t;
}

type body =
  | Lines of Rect.t  (** The summary or the Rocq proof, on its own. *)
  | Evidence_over_rejection of part * part

type t = {
  notices : Rect.t;  (** What is wrong with the verification read. *)
  title : Rect.t;
  task : Rect.t;  (** What the title says, on a card too short for one. *)
  verdict : Rect.t;  (** Empty before the verifier has one. *)
  tabs : Rect.t;
  body : body;
  keys : Rect.t;
}

val notices_and_rest : Rect.t -> Work_store.t -> Rect.t * Rect.t
(** The rect is the inside of the card. A verification that the read does not
    hold has only these. *)

val of_request :
  bp:Masc_tui_ui.Layout.breakpoint ->
  Rect.t ->
  Work_store.t ->
  Wire_verification.verification_request ->
  t

val lines_rect : t -> Rect.t
(** Where the lines of the open tab are. *)

val max_scroll : lines:int -> rejection_rows:int -> t -> int
(** The evidence and the rejection scroll together, so the longer one decides. *)
