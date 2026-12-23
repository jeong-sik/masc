(** What the Models screen says of the line a person is on: what the line itself
    has no room for, the most useful first, after the name of what stands there. The
    dashboard's Models screen says the same. *)

open Masc_tui_core
open Masc_tui_protocol

val line : clock:Models_words.clock -> Wire_models.t -> Models_rows.t -> Say.t list

val shares_a_login : string list -> Say.t
(** Of an account on the same login as the ones with these labels. *)

val old_ways : Wire_models.t -> Say.t list
(** Stands where the orders would be, for settings that {!Models_edit.keeps_old_ways}. *)
