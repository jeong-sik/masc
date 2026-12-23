(** Choosing a model on the Models screen: one list over every service that
    typing narrows, how hard the model reasons, and which accounts answer. *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write

type purpose =
  | Change of Models_edit.at
  | Add of owner
  | First_of of string option
      (** The first step of a new order. An order nobody named takes the name of
          its first model. *)
  | Everywhere of { service : string; model : string }
      (** In every step that calls this model. *)
  | Describe of { service : string; model : string }
      (** Only what is written down of a model the catalog does not know. *)

type line =
  | Offered of { service : service; offer : offer }
  | Written of { service : service; model : string }
      (** The model's own name, and nothing the settings say of it: what was
          typed, or what is called now and no longer offered. *)

type manner =
  | As_each_step_says  (** Only when a model is replaced everywhere. *)
  | Up_to_service
  | Reasons of effort
  | Thinks of bool

type question = {
  window : string;  (** What was typed so far. *)
  tools : bool option;
}
(** What has to be said of a model nobody describes. *)

type t = private {
  purpose : purpose;
  query : string;
  cursor : int option;
      (** [None] when what is called now is not on the list: nothing else is
          chosen in its place. *)
  manner : manner;  (** What was asked for, whichever line the cursor is on. *)
  accounts : string list option;
  drops_values : bool;
      (** Whether the steps stop sending their own request values along. *)
  question : question option;
}

val start : Wire_models.t -> purpose -> t
(** On the model the step calls now. [Describe] starts with the question. *)

val lines : Wire_models.t -> t -> line list
val current : Wire_models.t -> t -> line option
val service_of : line -> service
val model_of : line -> string

val is_present : t -> line -> bool
(** Whether this is what is called now. *)

val needs_tools : Wire_models.t -> t -> line -> bool
(** Whether an order calls the model, or will: no Keeper can do without tools. *)

val manner_of : spec -> manner
(** What a step asks of its model now. *)

val manners : t -> line -> manner list
(** What the model takes. Empty when it has nothing to choose. *)

val unlisted_manner : t -> line -> manner option
(** What the step says now although nobody lists it for the model. It stays one
    of the {!manners}, so that it is only changed by a person. *)

val names_manner : manner list -> Say.t
(** What is chosen with these: how hard it thinks, or whether it does. *)

val manner : t -> line -> manner option
(** The one that is saved with the line: what was asked for when the model
    takes it, and the first choice when it does not. *)

val callers : t -> line -> string list option list
(** Which accounts can answer. [None] is the service's own order. Empty when
    there is nothing to choose. The ones the step names stay among them. *)

val caller : t -> line -> string list option

val values : Wire_models.t -> t -> line -> (string * Yojson.Safe.t) list
(** What the steps that change together send along of their own, each value
    once. The new model may not take it, so a person can drop it. Empty for a
    single step, and where the values are {!left_behind}. *)

val left_behind : Wire_models.t -> t -> line -> (string * Yojson.Safe.t) list
(** What is sent along now and not with this line: the model is of another
    service, and no value goes there. *)

val accounts_left : Wire_models.t -> t -> line -> string list
(** The accounts the steps name now, when the line is of another service and takes
    their place everywhere. For a single step the choice shows who answers. *)

val follow : before:Wire_models.t -> after:Wire_models.t -> t -> t
(** Stays on the same model when the settings are read again. *)

val move : Wire_models.t -> int -> t -> t
val turn_manner : Wire_models.t -> int -> t -> t
val turn_accounts : Wire_models.t -> int -> t -> t
val turn_values : t -> t

val type_text : string -> t -> t
(** Into the open question, or else into the search. *)

val backspace : t -> t
val turn_tools : t -> t
val ask : t -> t
(** Opens the question, as when the server says the window is not known. *)

val stop_asking : t -> t
