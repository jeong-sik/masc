(** What went with an account that was disconnected, and what is still there. *)

open Masc_tui_core
open Masc_tui_protocol

val by_list :
  Wire_models.t ->
  Wire_models_write.lone_step list ->
  (Wire_models_write.owner * Wire_models.spec list) list
(** The steps, by the list they were in. *)

val leaves_login : Wire_models.t -> string -> bool
(** Whether the account was a login, which stays on this computer. *)

val says :
  Wire_models.t -> account:string -> with_steps:Wire_models_write.lone_step list -> Say.t
(** The settings are those from before it, which is what the steps count. *)
