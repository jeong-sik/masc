(** The keys of what is open over the Models screen. *)

open Masc_tui_protocol

val bindings : Wire_models.t -> Models_panel.t -> Models_binding.t list

val type_text : Wire_models.t -> string -> Models_panel.t -> Models_panel.t
val backspace : Wire_models.t -> Models_panel.t -> Models_panel.t
(** The first that the words leave is chosen then. *)

val move : Wire_models.t -> int -> Models_panel.t -> Models_panel.t
