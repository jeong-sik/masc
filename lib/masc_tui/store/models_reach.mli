(** What a change does, said before it is saved. *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models_write

val keepers : int -> Say.t
(** [Keeper 34명]. *)

val jobs : int -> Say.t
(** [내부 작업 2개]. *)

val users : walkers:int -> followers:int -> Say.t option
(** The Keepers and the jobs an order serves, as the subject of a sentence.
    [None] when there are none. *)

val step : Wire_models.t -> owner -> int -> Say.t option
(** Who calls the step at this place (from 0), and when. *)

type places = {
  steps : Models_edit.at list;  (** Every step that calls the model. *)
  owners : owner list;  (** Each once, as they are shown. *)
  walkers : int;  (** The Keepers that walk one of them. *)
}

val places : Wire_models.t -> service:string -> model:string -> places
val choice : Wire_models.t -> Models_choice.t -> Models_choice.line -> Say.t list
