(** The keys of the windows that connect an account, and of getting into
    one. *)

open Masc_tui_protocol
open Wire_models

val look : Models_connect.aim -> Models_binding.act
(** Opens the window and has what can be connected read anew. *)

val again : service -> string -> Models_binding.t
(** Gets into an account that is connected: with another login of its client,
    or with another key. *)

val connect : Wire_models.t -> Models_connect.t -> Models_binding.t list

val remove_login :
  Models_connect.kept -> behind:Models_connect.t -> is_sent:bool -> Models_binding.t list

val get_in :
  Wire_models.t ->
  Models_entry.t ->
  behind:Models_connect.t option ->
  Models_binding.t list
