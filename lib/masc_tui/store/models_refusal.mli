(** Why the Models screen could not save a change, and what a person can do
    about it. *)

open Masc_tui_core
open Masc_tui_protocol

val refusal : Wire_models.t -> Wire_models_answer.refusal -> Say.t
val obstacle : Wire_models.t -> Models_edit.obstacle -> Say.t
