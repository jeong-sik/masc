(** What goes with an account that is disconnected, and what is still there. *)

open Masc_tui_core
open Masc_tui_protocol

val only_of : Wire_models.t -> string -> Wire_models_write.lone_step list
(** The steps that no other account answers, as far as the settings say. The server
    alone decides, and names the ones that go. *)

val emptied : Wire_models.t -> Wire_models_write.lone_step list -> string list
(** The orders that have no other step. *)

val spec_of : Wire_models.t -> Wire_models_write.lone_step -> Wire_models.spec option

val is_same_model :
  before:Wire_models.t -> after:Wire_models.t -> Wire_models_write.lone_step -> bool
(** Whether what stands at the step says the same in both. *)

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
