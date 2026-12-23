(** What is saved of a choice on the Models screen, or what a person has to say
    first. *)

open Masc_tui_core
open Masc_tui_protocol

type ability =
  | Its_own  (** An official client sees to it. *)
  | Has_to_have  (** What calls the model cannot do without it. *)
  | Not_known  (** Only somebody can say it. *)
(** What is known of a model nobody describes. *)

val tools : Wire_models.t -> Models_choice.t -> Models_items.line -> ability

val images : Wire_models.t -> Models_choice.t -> Models_items.line -> ability
(** Whether it reads them. Unlike with tools, nobody has to say it. *)

val new_name : Wire_models.t -> string option -> Models_items.line -> string
(** What a new order that starts with the line is called: {!Models_edit.first_order}
    when it answers everybody, or else a name after the model that no other order
    has. *)

val why_nothing : Wire_models.t -> Models_choice.t -> Say.t
(** Why {!Models_choice.current} is [None]. *)

val says_facts : Wire_models.t -> Models_choice.t -> Models_items.line -> bool
(** Whether something about the model itself is saved along with the choice. *)

val replacement_of :
  Wire_models.t -> Models_choice.t -> Models_items.line -> Wire_models_write.replacement
(** What the line and the manner chosen with it put in the place of a model. *)

type decision =
  | Save of Models_edit.t
  | Ask_first of Models_choice.t
      (** The question has to be answered before this is saved. *)
  | Same_as_now
  | Nothing_chosen
  | No_window  (** What was typed is no number of tokens. *)
  | No_tools  (** Nobody said whether the model takes tools. *)

val decide : Wire_models.t -> Models_choice.t -> decision
