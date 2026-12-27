(** The empty group a workspace administrator can create from the palette. *)
open Masc_tui_core
open Masc_tui_protocol

val title : Say.t
val fields : Model.modal_form_field list
val multiline : string -> bool
val help : string -> Say.t option
val creation : raw_text:(string -> string) -> Wire_keeper_group.creation
