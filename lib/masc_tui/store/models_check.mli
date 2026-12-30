(** Whether an answer comes. Each step is asked one short question, and what
    came of it stands on its line. A person starts it, and it follows an account
    that somebody just got into, because it uses the allowance up. *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models

type about =
  | Order of string  (** Each of its steps, by the account it calls first. *)
  | Step of Models_edit.at  (** One step, by each of its accounts. *)
  | Account of string  (** One step that calls the account, by it alone. *)

type since =
  | Asked_for
  | Connected of {
      suggested : Wire_model_connections.suggestion option;
      places : Wire_models_answer.places;
          (** What calls the new account, as the server said. *)
      put : Models_save.put;
      saved_as : string;  (** The revision it left. *)
    }
  | Got_into  (** Somebody signed in to the account again, or replaced its key. *)

type line = {
  spec : spec;  (** As it was sent. *)
  first_account : string option;  (** What the saved settings would call first. *)
  outcome : Wire_model_check.outcome option;  (** [None] until it is known. *)
}

type progress =
  | Asking
  | Over
  | Broken of { why : Say.t; may_be_asked : bool }
      (** No more answers come. A step without one may have been asked all the same,
          unless the server never began. *)

type t = {
  attempt : int;
  revision : string;
  about : about;
  since : since;
  lines : line list;
  progress : progress;
  cursor : int;
}

val specs : Wire_models.t -> since -> about -> spec list
(** What is asked. A step goes as it is, whole, with only its accounts replaced:
    the server counts anything else as another step. Empty when there is nothing
    to ask, such as an account whose service offers no model yet. *)

val start : settings:Wire_models.t -> attempt:int -> since -> about -> spec list -> t
val heard : Wire_model_check.event -> t -> t
val ended : may_be_asked:bool -> (unit, Say.t) result -> t -> t
(** A normal EOF is incomplete if any distinct step has no readable reply. *)

val move : int -> t -> t
val current : t -> line option

(** {1 What can be done about it} *)

val account_of : line -> string option
(** Who was asked, or is being asked, when that is one account. *)

val may_get_in : line -> bool
(** Whether another login or key can help. *)

type follow_up =
  | Nothing_left
  | Into_order of string
      (** No order calls the new account yet. This is the one to put it in: the
          default when there is one. *)

val follow_up : Wire_models.t -> t -> follow_up
