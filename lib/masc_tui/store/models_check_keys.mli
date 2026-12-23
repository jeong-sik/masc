(** The keys of the window that says whether an answer comes, and of the one
    that takes an account out. *)

open Masc_tui_protocol

val check : Models_store.t -> Wire_models.t -> Models_check.t -> Models_binding.t list
val disconnect :
  account:string -> again:bool -> Models_panel.cost -> Models_binding.t list
