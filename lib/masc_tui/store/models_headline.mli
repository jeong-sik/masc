(** Whether everybody can answer, and what needs a person. The dashboard's
    Models screen says the same. *)

open Masc_tui_core
open Masc_tui_protocol

val everybody : Wire_models.t -> Models_sentence.t list

val stuck : clock:Models_words.clock -> Wire_models.t -> Wire_models.order -> Say.t option
(** Of an order nothing in it can answer. *)

val left_out : clock:Models_words.clock -> Wire_models.t -> Wire_models.job -> Say.t option
(** Of a job that follows the default order, when that order can answer and
    nobody in it can do the job. *)

val not_running : Wire_models.t -> Say.t
(** Why a job with no steps does not run. *)

val cut_off : Wire_models.t -> Say.t option
(** Of the spare order, when it is no help to an order in use: a turn does not
    go on to a model that reads less at once than it may have used. While one
    of its steps can take the turn, only the reason of a Keeper says more. *)
