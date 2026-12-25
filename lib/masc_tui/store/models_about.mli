(** What the Models screen says of the line a person is on: what the line itself
    has no room for, the most useful first, after the name of what stands there. The
    dashboard's Models screen says the same. *)

open Masc_tui_core
open Masc_tui_protocol

val line : clock:Models_words.clock -> Wire_models.t -> Models_rows.t -> Say.t list

val picked : Wire_models.t -> Wire_models.media -> Say.t option
(** The model MASC finds for the seat by itself, or that it finds none: while nobody
    chose one, and to make images also while the chosen one is away. That it finds none
    is not said while the server runs no settings. *)

val quiet_jobs : Wire_models.t -> Say.t list
(** The names of the jobs that are folded away. *)

val shares_a_login : string list -> Say.t
(** Of an account on the same login as the ones with these labels. *)
