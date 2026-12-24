(** What the Models screen says of a change once it is saved. The dashboard's
    Models screen says the same. *)

open Masc_tui_core
open Masc_tui_protocol

val saved : Wire_models.t -> Models_edit.t -> Say.t
(** The settings are those the change was made on. *)

val connected : string -> Say.t
(** Of an account of this service or server. *)
