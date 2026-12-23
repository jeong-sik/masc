(** Connecting an account and getting into one, as lines. *)

open Masc_tui_store

val connect : Screen_models_line.view -> Models_connect.t -> Screen_models_window.t
val get_in : Screen_models_line.view -> Models_entry.t -> Screen_models_window.t

val joining :
  Screen_models_line.view ->
  Models_save.joining ->
  Models_sentence.t list ->
  Screen_models_window.t
(** While the account is being connected. *)

val disconnect :
  Screen_models_line.view -> account:string -> again:bool -> Models_panel.cost -> Screen_models_window.t

val remove_login :
  Screen_models_line.view -> Models_connect.kept -> is_sent:bool -> Screen_models_window.t
