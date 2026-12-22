(** The keys of what is open over the Models screen. *)

open Masc_tui_protocol

val bindings : Models_store.t -> Wire_models.t -> Models_panel.t -> Models_binding.t list

val type_text : string -> Models_panel.t -> Models_panel.t
val backspace : Models_panel.t -> Models_panel.t
val move : Wire_models.t -> int -> Models_panel.t -> Models_panel.t
