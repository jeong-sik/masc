(** The keys that edit what is selected. *)

open Masc_tui_core

val edit_or_export : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
(** Exports the artifact in view. Otherwise opens the form, or the page of the
    settings, that edits what the inspector or the tab shows. On the two
    memory views it switches to how a memory changed. *)

val open_external_editor : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
(** Opens the settings' file, the Runtime configuration or the selected wiki
    page in [$EDITOR]. *)
