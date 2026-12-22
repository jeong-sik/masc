(** The way of a Keeper's turn: the steps of its order, then those of the spare
    one. The server says which account is called next and which are passed over.
    This finds what that leaves before and behind it. *)

open Masc_tui_protocol
open Wire_models

type place = {
  order : string;
  index : int;  (** Counted from 0. *)
  step : step;
  calls : call list;
      (** Those of the step that the turn can come to. It calls no runtime
          twice, so the spare order has none that the first one has. *)
  fits : bool;
      (** [false] for a step of the spare order that reads less at once than
          the turn may be long. The turn does not go on to it. *)
}

type passed =
  | Misfit  (** The server calls no step whose settings do not fit. *)
  | Too_small  (** It does not {!place.fits}. *)
  | Accounts of skip list

val passed : Wire_models.t -> own:string -> keeper -> (place * passed) list
(** What the turn of a Keeper on [own] goes past before its next call, as it
    comes to it. *)

type behind = {
  same_model : bool;  (** Another account of the step that is called next. *)
  later : place option;  (** The first step after it. *)
}

val behind : Wire_models.t -> own:string -> keeper_position -> behind
(** Who is ready when the next call fails. *)

val may_go_unanswered : Wire_models.t -> keeper -> bool
(** Of the next turn of a Keeper: nobody is left but accounts that did not
    answer last time. *)

val is_cut_off : Wire_models.t -> order -> bool
(** Of an order whose turns the spare one is no help to, as they fit none of
    its steps. *)
