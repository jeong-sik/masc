(** The way of a Keeper's turn: what it goes past before its next call, and who
    is called after that one. The server says both. This finds the steps they
    are about. *)

open Masc_tui_protocol
open Wire_models

type place = {
  order : string;
  index : int;  (** Counted from 0. *)
  step : step;
  fits : bool;
      (** [false] for a step of the spare order that reads less at once than
          the turn may be long. The turn does not go on to it. *)
}

val is_next : keeper -> place -> bool
(** Whether the next call is one of this step. *)

type passed =
  | Misfit  (** The server calls no step whose settings do not fit. *)
  | Too_small  (** It does not {!place.fits}. *)
  | Nobody  (** It has no account to call until a person sees to it. *)
  | Accounts of skip list

val passed :
  clock:Models_words.clock -> Wire_models.t -> own:string -> keeper -> (place * passed) list
(** What the turn of a Keeper on [own] goes past before its next call, as it
    comes to it. *)

type behind = {
  same_model : bool;  (** Another account of the step that is called next. *)
  later : keeper_position option;  (** The first one of another step. *)
}

val behind : keeper_position -> keeper_position list -> behind
(** Of the next call and those the server lists after it. *)

type last_resort = {
  spare : string;
  answers : bool;  (** Whether anybody there can be called now. *)
}

val last_resort :
  Wire_models.t -> own:string -> keeper -> keeper_position -> last_resort option
(** The order the turn goes on to when every step of its own fails. [None] while the
    turn is there already, or comes to it with the next step. *)

val is_ready : Wire_models.t -> keeper_position -> bool
(** Whether the last call on that account answered, or it was not called yet. *)

type outlook =
  | Answers  (** One of its calls goes to an account that is ready. *)
  | Outside
      (** None does, and it also calls a model that no order has. The server does
          not say whether that one is ready. *)
  | Retried  (** Every call it makes goes to an account that did not answer last time. *)
  | Stuck  (** It calls nobody. *)

val outlook : Wire_models.t -> keeper -> outlook
(** What comes of the next turn of a Keeper on an order. *)
