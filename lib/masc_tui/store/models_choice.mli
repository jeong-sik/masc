(** Choosing a model on the Models screen: one list over every service that
    typing narrows, how hard the model reasons, and which accounts answer. *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Models_items

type chosen = {
  call : Models_edit.call;
  limit : int option;  (** The most context the whole order uses, typed after this model. *)
}
(** A model of an order that is not made yet. *)

type purpose =
  | Change of Models_edit.at
  | Add of owner
  | New_order of { for_everybody : bool; chosen : chosen list }
      (** The next model of an order that is saved whole, after these. *)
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
  images : bool option;  (** Whether it reads them. *)
}
(** What has to be said of a model nobody describes. *)

type focus = First_match | On_line of int | Finish_order | No_selection | Listing_expired

type t = private {
  purpose : purpose;
  query : string;
  focus : focus;
      (** A lost selection must never act like an intentional end of an order. *)
  manner : manner;  (** What was asked for, whichever line the cursor is on. *)
  accounts : string list option;
  drops_values : bool;
      (** Whether the steps stop sending their own request values along. *)
  question : question option;
  listings : listings;
  leads : string option;  (** The service whose models go first. *)
}

val start : Wire_models.t -> purpose -> t
(** On the model the step calls now. [Describe] starts with the question, and
    with what is written down already. *)

val suggest :
  Wire_models.t -> service:string -> Wire_model_connections.suggestion -> t -> t
(** Puts the cursor on the model, with its effort. *)

val items : Wire_models.t -> t -> item list

val unfit : Wire_models.t -> t -> unfit list
(** The model of the typed name, where it cannot do the work. *)

val passed_over : Wire_models.t -> t -> line option
(** A model the words name, which does not take the effort or the size typed after
    them. It is not among the {!items}. One that was named in full goes first, and
    then no model with a longer name is among them either. *)

val typed : t -> line -> Models_typed.t
(** How the text reads for the line. *)

val takes_effort : t -> line -> effort -> bool

val known_size : t -> line -> int option
(** The context of the model, as the settings or its server say it. *)

val typed_size : t -> line -> int option
(** The context of a model nobody describes, as it was typed after the name. *)

val typed_limit : t -> line -> int option
(** The limit of the new order, typed after the name of a model whose size is known. *)

val limit : int option list -> int option
(** What holds the whole order: the lowest one that was typed. *)

val finds_nothing : Wire_models.t -> t -> bool
(** Something was typed that names no model, not even one that cannot do the work. *)

val cursor : items:item list -> t -> int option
(** The position to highlight in this list. A search result is automatically
    selected only for one exact identity. A partial match needs a choice. *)

val under_cursor : Wire_models.t -> t -> item option

val for_everybody : t -> bool
(** Whether it makes an order that every Keeper goes over to. *)

val ready : t -> (chosen * chosen list) option
(** The models of a new order, while none is about to go into it with them. *)

val is_present : t -> line -> bool
(** Whether this is what is called now. *)

val current : Wire_models.t -> t -> line option
(** The model under the cursor. *)

val has_to : Wire_models.t -> t -> line -> need -> bool
(** Whether the model has to do this, where it is put or where it is called
    already. For an order it takes tools, which no Keeper can do without. *)

val manners : t -> line -> manner list
(** What the model takes. Empty when it has nothing to choose. *)

val unlisted_manner : t -> line -> manner option
(** What the step says now although nobody lists it for the model. It stays one
    of the {!manners}, so that it is only changed by a person. *)

val names_manner : manner list -> Say.t
(** What is chosen with these: how hard it thinks, or whether it does. *)

val manner : t -> line -> manner option
(** The one that is saved with the line: what was asked for when the model
    takes it, and the first choice when it does not. An effort typed after the name
    goes first. *)

val keeps_manner : t -> line -> spec -> bool
(** Whether it is what the step asks for now. *)

val manner_lost : t -> line -> Say.t option
(** What the step says of how hard to reason, when the model that takes its place does
    not take it and nothing else was chosen. *)

val leaves_efforts_open : line -> bool
(** Whether a step can call an account that does not say how hard the model can think.
    An official client judges that for itself. *)

val efforts_to_state : Wire_models.t -> t -> line -> effort list option
(** The levels the edit asks for, plus those used by admitted steps of the
    target model. [None] when no new level needs a declaration, or when the
    service already names the supported levels. *)

val said_of_images : line -> bool option
(** Whether the model reads them, as far as anybody says. *)

val images : line -> bool option list
(** What a person can say of it. [None] is nothing, while nobody has said it. *)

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

(** {1 Models the catalog does not know} *)

val ask_account : Wire_models.t -> request:Wire_model_listing.request -> t -> t
(** Its server is asked now. *)

val look_at : Wire_models.t -> service:string -> request:Wire_model_listing.request -> t -> t
(** Asks the server of the account too. What it has goes first, and the cursor
    waits for that. *)

val awaits : Wire_models.t -> request:Wire_model_listing.request -> t -> bool
(** The account, request and current settings all still match. *)

val heard :
  ?defer:bool ->
  Wire_models.t ->
  request:Wire_model_listing.request ->
  (Wire_model_listing.model list, Say.t) result ->
  t ->
  t
(** A deferred answer consumes the attempt but is not a choice yet. *)

val confirm_listings : Wire_models.t -> t -> t
(** After following a fresh settings read, show only the answers for that file. *)

val lost : reason:Say.t -> t -> t
(** What was asked is answered no more. *)

val listed_as : t -> line -> Wire_model_listing.model option
(** As {!Models_items.said_of}. *)

(** {1 Moving and writing} *)

val remaining_order : t -> t option
(** Select just the independent steps that survived a changed listing. The
    person must still decide whether to save them. *)

val retire_listings : t -> t
(** Drop only the listing-dependent draft steps. Enter will not submit a prefix. *)

val follow : before:Wire_models.t -> after:Wire_models.t -> t -> t
(** Stays on the same line when the settings are read again. A change of file
    retires model listings, their pending requests and any steps picked from
    them. Keep independently entered steps until the person confirms them. *)

val move : Wire_models.t -> int -> t -> t
val turn_manner : Wire_models.t -> int -> t -> t
val turn_accounts : Wire_models.t -> int -> t -> t
val turn_values : t -> t

val type_text : string -> t -> t
(** Into the open question, or else into the search. *)

val backspace : t -> t
(** With nothing typed, the last model of a new order is chosen no more. *)
val turn_tools : t -> t
val turn_images : Wire_models.t -> int -> t -> t

val said_so_far : t -> line -> question
(** What the settings and the servers say of the model. *)

val ask : ?said:question -> t -> t
(** Opens the question, as when the server says the window is not known. What is
    [said] is filled in. *)

val stop_asking : t -> t
