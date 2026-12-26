(** The built-in quiz uses the installation's group and host settings.
    Sources stay off until the operator selects them. *)

open Masc_tui_core
open Masc_tui_protocol

val offered :
  carried:Wire_lane_addon_packages.carried_package option ->
  Wire_lane_addon_packages.addon_package_preview -> bool

val fields : lang:Say.lang -> Model.modal_form_field list
val is_source : string -> bool
val switches : string list
val timezone : string

val source_text :
  lang:Say.lang -> fields:Model.modal_form_field list ->
  read:(string -> string) -> string -> (string, string) result
(** Append the chosen binding only to a quiz registration header. A declaration
    edited in full, including an existing quiz, keeps its original text. *)
