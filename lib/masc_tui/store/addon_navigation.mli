open Masc_tui_core

val show : Runtime_state.addon_view -> Model.t -> Model.t * Cmd.t list
val toggle : Runtime_state.addon_view -> Model.t -> Model.t * Cmd.t list
val logs : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
