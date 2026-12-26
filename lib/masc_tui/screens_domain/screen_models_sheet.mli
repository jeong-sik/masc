(** What is open over the Models screen, as lines. *)

open Masc_tui_store

val window :
  rows:int -> Screen_models_line.view -> Models_store.t -> Models_panel.t -> Screen_models_window.t
(** [rows] excludes the key hints and the refusal from the last save. *)
