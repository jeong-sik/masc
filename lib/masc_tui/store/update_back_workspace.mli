(** Back with no overlay. Focused inputs get the key before the active
    detail, workspace return history and list filters. *)

open Masc_tui_core

val back : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
