(** Whether a change is in the settings. When the answer to a save never comes, or
    somebody else saved first, this is how to tell that nothing is left to do. *)

open Masc_tui_protocol

val holds : Wire_models.t -> Wire_models_write.change -> bool
