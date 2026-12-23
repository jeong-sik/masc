(** What stands on a line of the Models screen, by name. *)

open Masc_tui_core
open Masc_tui_protocol

val of_row : Wire_models.t -> Models_rows.t -> Say.t option
(** [None] for a line that stands for several things: what is said of it names
    them. *)
