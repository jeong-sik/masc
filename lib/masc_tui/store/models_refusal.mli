(** Why the Models screen could not save a change, and what a person can do
    about it. *)

open Masc_tui_core
open Masc_tui_protocol

val refusal : Wire_models.t -> Wire_models_answer.refusal -> Say.t

val place : Wire_models_answer.refusal -> Wire_models_answer.place option
(** What {!refusal} is about, where it does not say so itself. *)

val obstacle : Wire_models.t -> Models_edit.obstacle -> Say.t
