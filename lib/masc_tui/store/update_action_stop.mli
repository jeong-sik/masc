(** The key that says no to what is selected: rejects, cancels, deletes,
    detaches or shuts down. *)

open Masc_tui_core

val entity_reject_or_cancel : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
(** Under an overlay it does nothing. A Gate rule, a prompt override and a
    preset are removed at once; the rest open a form that asks first. *)
