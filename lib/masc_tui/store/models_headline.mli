(** Whether everybody can answer, and what needs a person. The dashboard's
    Models screen says the same. *)

open Masc_tui_core
open Masc_tui_protocol

val everybody : Wire_models.t -> Models_sentence.t list

val stuck : clock:Models_words.clock -> Wire_models.t -> Wire_models.order -> Say.t option
(** Of an order nothing in it can answer. *)

val idle : clock:Models_words.clock -> Wire_models.t -> Wire_models.job -> Say.t option
(** {!Models_rows.idle} in words, with what a person can do about it. *)

val waiting : Wire_models.job list -> Say.t option
(** Of all the jobs that wait for the first order. *)

val cut_off : Wire_models.t -> Say.t option
(** Of the spare order, when it is no help to an order in use: a turn does not
    go on to a model that reads less at once than it may have used. While one
    of its steps can take the turn, only the reason of a Keeper says more. *)
