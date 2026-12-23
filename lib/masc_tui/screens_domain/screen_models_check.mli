(** Whether an answer comes from the models that were asked, as lines. *)

open Masc_tui_store

val window : Screen_models_line.view -> Models_check.t -> Screen_models_window.t
