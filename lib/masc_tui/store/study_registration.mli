(** The built-in quiz uses the installation's group and host settings.
    Sources stay off until the operator selects them. *)

open Masc_tui_core

val package : string
val fields : lang:Say.lang -> Model.modal_form_field list
val is_source : string -> bool
val switches : string list
val timezone : string

val binding :
  lang:Say.lang -> read:(string -> string) -> (Otoml.t, string) result
