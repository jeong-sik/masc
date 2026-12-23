(** What a change did, as a name for it: [「main」 순서에 X 모델을 더한 것]. It is
    said of a change that is taken back, or made again after that. What
    {!Models_says} says of a saved change can be how things stand from then on, and
    that is not so any more once the change is gone.

    A phrase, so what it is put into ends the sentence. *)

open Masc_tui_core
open Masc_tui_protocol

val of_edit : Wire_models.t -> Models_edit.t -> Say.t
(** The settings are those the change was made on. *)

val connected : string -> Say.t
(** Of an account of this service or server. *)
