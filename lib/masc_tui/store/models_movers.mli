(** Keepers that go to another order can read less there than where they were, and can
    leave nobody behind. *)

open Masc_tui_core
open Masc_tui_protocol

type lost = {
  only : string option;  (** The one Keeper that moves. *)
  movers : int;
  losing : int;  (** How many of them read less than before. *)
  from : int option;  (** [None] when they come from different sizes. *)
  to_ : int;
}

val will_lose : Wire_models.t -> Models_edit.t -> lost option
(** Before the change is saved. [None] when nobody moves with it, or nobody loses. *)

val have_lost : Models_edit.t -> before:Wire_models.t -> Wire_models.t -> lost option
(** Once it is saved, by what the server says before and after. Only of the Keepers
    that are where the change put them. *)

val says : Models_drop.tense -> lost -> Say.t

val emptied : before:Wire_models.t -> Wire_models.t -> string list
(** The orders that Keepers used before, and none does now. *)

val says_emptied : string list -> Say.t option
