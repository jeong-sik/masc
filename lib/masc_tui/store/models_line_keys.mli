(** The keys of the line the person is on. *)

open Masc_tui_protocol

val bindings :
  Models_store.t -> Wire_models.t -> Models_rows.t -> Models_binding.t list

val nothing_chosen : Models_binding.t list
(** While the line the person was on is gone. The keys of a line say so, instead of
    going on to the app. *)
