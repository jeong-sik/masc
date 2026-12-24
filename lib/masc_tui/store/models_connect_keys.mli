(** The keys of the windows that connect an account, and of getting into
    one. *)

open Masc_tui_protocol
open Wire_models

val look : Models_binding.act
(** Opens the window and has what can be connected read anew, and the settings. *)

val again : service -> account -> Models_binding.t
(** Gets into an account that is connected: with another login of its client,
    which a person does at a terminal when the server says so, or with another
    key. When its program is not on the computer of the server, {!look} instead,
    at the line of its service. *)

val connect : Wire_models.t -> Models_connect.t -> Models_binding.t list

val remove_login :
  Models_connect.kept -> behind:Models_connect.t -> attempt:int option -> Models_binding.t list

val get_in :
  Wire_models.t ->
  Models_entry.t ->
  behind:Models_connect.t option ->
  Models_binding.t list
