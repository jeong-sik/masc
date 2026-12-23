(** A model that the servers of some accounts listed and nothing else knows. A step
    can call other accounts than those. *)

open Masc_tui_core
open Masc_tui_protocol

type missed =
  | Not_called of { found : string list; can_choose : bool }
      (** The step calls none of the accounts it was found on. *)
  | Turned_off of string list  (** It would call these, and they are off. *)
  | Not_called_by of { found : string list; steps : Models_edit.at list }
      (** Some of the steps it goes into call none of them. *)

val missed : Wire_models.t -> Models_choice.t -> Models_items.line -> missed option

val not_called : Wire_models.t -> Models_choice.t -> Models_items.line -> Say.t list
(** What was {!missed}, in words. *)

val beside_others : Wire_models.t -> Models_choice.t -> Models_items.line -> string list
(** The accounts it was found on, when a step calls others besides them. Those may not
    have the model. *)

val gone_past : Wire_models.t -> Models_choice.t -> Models_items.line -> Say.t list
(** That, in words. *)
