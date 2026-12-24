(** Why the Models screen could not save a change, and what a person can do
    about it. *)

open Masc_tui_core
open Masc_tui_protocol

val refusal : Wire_models.t -> Wire_models_answer.refusal -> Say.t

val place : Wire_models_answer.refusal -> Wire_models_answer.place option
(** What {!refusal} is about, where it does not say so itself. *)

type remedy =
  | Say_window  (** Say how large the context of the model is. *)
  | Give_key  (** Another one. *)
  | Drop_step of Wire_models_write.lone_step
      (** Take the step out too: nobody else answers it. *)
  | Fill_order of string  (** Put another model in it first. *)

val remedy : Wire_models_answer.refusal -> remedy option
(** What the window the change was made in can offer next. *)

val obstacle : Wire_models.t -> Models_edit.obstacle -> Say.t
