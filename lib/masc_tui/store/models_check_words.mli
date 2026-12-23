(** What the window that asks models for an answer says. *)

open Masc_tui_core
open Masc_tui_protocol

val title : Wire_models.t -> Models_check.t -> Say.t

val about : Wire_models.t -> Models_check.t -> Models_sentence.t list
(** Who calls the account that was just connected, and why nothing is asked or
    no more answers come. *)

type verdict = {
  tone : Models_standing.tone;
  short : Say.t;  (** What came of it, beside the model. *)
  more : Say.t list;  (** Why, and what to do. *)
}

val line : Wire_models.t -> Models_check.t -> Models_check.line -> verdict

val who : Wire_models.t -> Models_check.line -> Say.t
(** Who was asked: the account when it is known, and its service before. *)
