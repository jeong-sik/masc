(** What the window that gets a person into an account says. *)

open Masc_tui_core
open Masc_tui_protocol

val title : Wire_models.t -> Models_entry.t -> Say.t

val about : Models_entry.t -> Models_sentence.t list
(** What to do, and what became of it. *)

val page : Models_entry.t -> Say.t
(** What {!Models_entry.page_of} is. *)

val field_hint : Models_entry.t -> Say.t option
(** Stands where the person writes, while it is empty. [None] when nothing is
    to be written. *)
