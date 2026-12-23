(** One value a person writes on the Models screen: a new name or a number.
    Everything else is picked from a list. *)

open Masc_tui_core
open Masc_tui_protocol

type t =
  | Name_of_new_order
  | Name_of_order of string
  | Context_of_order of string
  | Context_of_every_order
  | Label_of_account of string
  | Calls_of_account of string  (** How many it takes at once. *)
  | Answer_of_job of string  (** How long one answer can be. *)

val title : Wire_models.t -> t -> Say.t

val note : Wire_models.t -> t -> Say.t option
(** What the value counts, and what leaving it empty means. *)

val now : Wire_models.t -> t -> string
(** What it is now, as a person would write it. *)

type reading =
  | Same  (** Nothing to save. *)
  | Change of Models_edit.t
  | Named of string option
      (** A new order, which still needs its first model. [None] when it was
          left empty. *)
  | Unreadable of Say.t

val read : Wire_models.t -> t -> opened_with:string -> string -> reading
(** What nobody touched since the window opened is {!Same}, also when somebody
    changed the value meanwhile: theirs stays. *)
