(** What the window that asks models for an answer says. *)

open Masc_tui_core
open Masc_tui_protocol

val title : Wire_models.t -> Models_check.t -> Say.t

val step_added :
  Wire_models.t -> string -> put:Models_save.put -> string list -> int option
(** The number of the step that was added for the account, among the orders that call
    it. [None] when none comes before it, or when other orders call the account
    too. *)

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
