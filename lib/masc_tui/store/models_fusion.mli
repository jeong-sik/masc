(** The seats of Fusion that name an order, in words. *)

open Masc_tui_core

val seats : string list -> Say.t
(** By the preset they are in. The server names one [trio.panel], and one this build
    does not know is shown as that. *)
