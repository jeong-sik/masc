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

val new_name : Wire_models.t -> first:string -> string
(** What a new order that starts with this model is called: {!Models_edit.first_order}
    when there is no other, or else a name after the model that no order has. *)

val why_nothing : Wire_models.t -> Models_choice.t -> Say.t
(** Why {!Models_choice.current} is [None]. *)

val not_found : Wire_models.t -> Models_choice.t -> Say.t
(** Why no line has the name that was typed: there is no such model, or it does not
    take what was typed after it. *)

type facts = {
  size : int option;  (** [None] while a person has still to say it. *)
  uses_tools : bool option;
  takes_efforts : Wire_models.effort list option;
  reads_images : bool option;
}

val facts : Wire_models.t -> Models_choice.t -> Models_items.line -> facts option
(** What is written down of the model itself along with the choice. [None] when
    nothing is. *)

val replacement_of :
  Wire_models.t -> Models_choice.t -> Models_items.line -> Wire_models_write.replacement
(** What the line and the manner chosen with it put in the place of a model. *)

type decision =
  | Save of Models_edit.t
  | Make of { first : Models_choice.chosen; next : Models_choice.chosen list }
      (** The models of the new order, with the one that is chosen now. *)
  | Ask_first of Models_choice.t
      (** The question has to be answered before this is saved. *)
  | Same_as_now
  | Nothing_chosen
  | No_window  (** What was typed is no number of tokens. *)
  | No_tools  (** Missing declaration or a required tool capability was denied. *)
  | No_images  (** An image reader needs explicit support. *)

val decide : Wire_models.t -> Models_choice.t -> decision

val new_order :
  Wire_models.t ->
  first:Models_choice.chosen ->
  next:Models_choice.chosen list ->
  for_everybody:bool ->
  Models_edit.t
