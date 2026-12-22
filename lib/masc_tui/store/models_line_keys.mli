(** The keys of the line the person is on. *)

open Masc_tui_protocol

val bindings :
  Models_store.t -> Wire_models.t -> Models_rows.t -> Models_binding.t list
