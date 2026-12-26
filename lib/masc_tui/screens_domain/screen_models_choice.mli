(** Choosing a model, as lines: the search, what it leaves, and what else is
    chosen with the model. *)

open Masc_tui_store

val window : rows:int -> Screen_models_line.view -> Models_choice.t -> Screen_models_window.t
