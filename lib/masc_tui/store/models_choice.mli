(** Choosing a model on the Models screen: one list over every service that
    typing narrows, how hard the model reasons, and which accounts answer. *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Models_items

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
  cursor : int;
  manner : manner;  (** What was asked for, whichever line the cursor is on. *)
  accounts : string list option;
  drops_values : bool;
      (** Whether the steps stop sending their own request values along. *)
  question : question option;
  listings : listings;
}

val start : Wire_models.t -> purpose -> t
(** On the model the step calls now. [Describe] starts with the question. *)

val suggest :
  Wire_models.t -> service:string -> Wire_model_connections.suggestion -> t -> t
(** Puts the cursor on the model, with its effort. *)

val look_at : Wire_models.t -> account:string -> t -> t
(** Puts the cursor on what asks the server of the account for its models. *)

val items : Wire_models.t -> t -> item list

val unfit : Wire_models.t -> t -> service list
(** The services whose model of the typed name cannot do the work. *)

val under_cursor : Wire_models.t -> t -> item option

val current : Wire_models.t -> t -> line option
(** The model under the cursor. *)

val needs_tools : Wire_models.t -> t -> bool
(** Whether an order calls the model: no Keeper can do without tools. *)

val manners : t -> line -> manner list
(** What the model takes. Empty when it has nothing to choose. *)

val names_manner : manner list -> Say.t
(** What is chosen with these: how hard it thinks, or whether it does. *)

val manner : t -> line -> manner option
(** The one that is saved with the line: what was asked for when the model
    takes it, and the first choice when it does not. *)

val keeps_manner : t -> line -> spec -> bool
(** Whether it is what the step asks for now. *)

val nobody_says : line -> bool
(** Whether neither the catalog nor the server says how hard the model can
    think. An official client judges that for itself. *)

val efforts_to_state : Wire_models.t -> t -> line -> effort list option
(** What a person says with the choice: the efforts that go out with the line,
    where {!nobody_says} that the model takes them. *)

val callers : t -> line -> string list option list
(** Which accounts can answer. [None] is the service's own order. Empty when
    there is nothing to choose. *)

val caller : t -> line -> string list option

val values : Wire_models.t -> t -> line -> (string * Yojson.Safe.t) list
(** What the steps that change together send along of their own, each value
    once. The new model may not take it, so a person can drop it. Empty for a
    single step, and where the values are {!left_behind}. *)

val left_behind : Wire_models.t -> t -> line -> (string * Yojson.Safe.t) list
(** What is sent along now and not with this line: the model is of another
    service, and no value goes there. *)

(** {1 Models the catalog does not know} *)

val ask_account : Wire_models.t -> account:string -> t -> t
(** Its server is asked now. *)

val heard :
  Wire_models.t ->
  account:string ->
  (Wire_model_listing.model list, Say.t) result ->
  t ->
  t
(** From the account, the cursor goes on to the first model it listed. *)

val lost : reason:Say.t -> t -> t
(** What was asked is answered no more. *)

val listed_as : t -> line -> Wire_model_listing.model option
(** What a server said of the model, whether or not the catalog knows it. *)

(** {1 Moving and writing} *)

val follow : before:Wire_models.t -> after:Wire_models.t -> t -> t
(** Stays on the same line when the settings are read again. *)

val move : Wire_models.t -> int -> t -> t
val turn_manner : Wire_models.t -> int -> t -> t
val turn_accounts : Wire_models.t -> int -> t -> t
val turn_values : t -> t

val type_text : string -> t -> t
(** Into the open question, or else into the search. *)

val backspace : t -> t
val turn_tools : t -> t

val ask : ?said:Wire_model_listing.model -> t -> t
(** Opens the question, as when the server says the window is not known. What
    [said] knows is filled in. *)

val stop_asking : t -> t
