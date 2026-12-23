(** What a choice changes beyond the step it is made for: how much its order reads
    at once, and the other steps that call the same model. *)

open Masc_tui_core
open Masc_tui_protocol

type narrowed = {
  order : string;
  from : int;
  to_ : int;
}

val narrowed : Wire_models.t -> Models_choice.t -> Models_items.line -> narrowed list
(** The orders that read less once the choice is saved. An order reads as much as its
    narrowest step. One that calls no account that is on does not count, and neither
    does a size that is still being typed. *)

val narrowed_by_adding : Wire_models.t -> order:string -> size:int option -> narrowed option
(** The same of a step for a new account, after the last one of the order. [None] too
    when nobody says how much the model reads. *)

val narrows : Wire_models.t -> Models_choice.t -> Models_items.line -> Say.t list
(** The same in words. *)

val narrows_by_adding : Wire_models.t -> order:string -> size:int option -> Say.t list

val narrowed_since : Wire_models.t -> Wire_models.t -> narrowed list
(** The orders that read less in the second than in the first, by what the server says
    of both. Not one whose limit is another: whoever set that said the size. *)

val has_narrowed :
  Models_edit.t -> before:Wire_models.t -> Wire_models.t -> Say.t list
(** The same in words, once the change is saved. Whoever types a size and saves at once
    has not read {!narrows}. *)

type fact =
  | Size
  | Tools
  | Efforts
  | Images

val said_anew : Wire_models.t -> Models_choice.t -> Models_items.line -> fact list
(** What the choice writes down of the model that the settings do not say now. *)

val shared : Wire_models.t -> Models_choice.t -> Models_items.line -> Say.t list
(** That the other steps of the model go by it too. *)
