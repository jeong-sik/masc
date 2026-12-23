(** What a person asks an account for when they check it: a model of the list
    the server gives, and how hard it thinks. Each field is chosen with the
    arrow keys. Only what the model is known to take is offered. *)

open Masc_tui_core
open Masc_tui_protocol

type choice = {
  model : string;
  effort : string option;  (** [None] leaves it to the service. *)
  thinking : bool option;
}

val to_choose : Account_store.offer -> (Wire_account.person_model list, Say.t) result
(** The models to choose from, one or more, or why there is none. *)

val is_field : string -> bool
(** Whether the key is a field of this form. Its value is only chosen: text
    typed into it would keep the effort and the switch of the model before. *)

val fields : models:Wire_account.person_model list -> string -> Model.modal_form_field list
(** The fields for this model. One that takes no effort and has no switch has
    neither field. *)

val choices :
  models:Wire_account.person_model list -> key:string -> Model.inline_modal_state -> string list
(** What the arrow keys go through on the field of this key. An empty text
    leaves the value to the service. *)

val choose :
  models:Wire_account.person_model list ->
  key:string ->
  string ->
  Model.inline_modal_state ->
  Model.inline_modal_state
(** Another model brings its own fields, with nothing chosen in them. *)

val chosen :
  models:Wire_account.person_model list -> Model.inline_modal_state -> (choice, Say.t) result
(** What to send. The list can be read again while the form is open, so a value
    that is no longer offered is an error. *)
