(** The list a model is chosen from: what the catalog knows, what the servers of
    the accounts say they have, and the name that was typed. *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models

type line =
  | Offered of { service : service; offer : offer }
  | Listed of { service : service; model : Wire_model_listing.model }
      (** The server of an account has it, and the catalog does not know it. *)
  | Written of { service : service; model : string }
      (** The model's own name, and nobody says anything of it: what was typed,
          or what is called now and no longer offered. *)

val service_of : line -> service
val model_of : line -> string

val without_maker : string -> string
(** What follows the maker: [kimi-k3] of [moonshotai/kimi-k3]. *)

type listing =
  | Asked of Wire_model_listing.request
  | Checking_settings of
      Wire_model_listing.request * (Wire_model_listing.model list, Say.t) result
  | Answered of Wire_model_listing.model list
  | Not_answered of Say.t
(** Which models the server of an account has. *)

type listings = (string * listing) list
(** By account. *)

type item =
  | Line of line
  | More of { service : service; account : account; listing : listing option }
      (** The server of this account can be asked which models it has. [None]
          before it was. *)

type need =
  | Tools
  | Images of media_seat
(** What a model has to do where it is put. *)

type wanted =
  | Only of { service : string; model : string }
  | Any of {
      needs : need list;
      now : (string * string) option;
          (** The service and the model that are called, which stay in the list
              whatever the model can do. *)
      leads : string option;  (** The service whose models go first. *)
      calls : string list;
          (** The services that are called there already. For a name nobody lists they
              go before the others. *)
    }

val is_named_by : query:string -> service -> string -> bool
(** Whether the words find this model of the service. *)

val likely : Wire_models.t -> calls:string list -> query:string -> string list
(** Of the services that are called there, those that have a model whose name starts
    like the typed one: [claude-opus-6] goes with [claude-opus-5-6]. *)

val items : Wire_models.t -> wanted -> listings -> query:string -> item list
(** In this order: what the catalog knows, what servers listed, the accounts
    whose server can be asked, and what was typed. All of the service that leads
    comes before that, and what was typed before its accounts. *)

type unfit = {
  service : service;
  accounts : account list;
      (** Those that cannot use it while another one can. None when nobody can. *)
}
(** A model that cannot do what is wanted. *)

val unfit : Wire_models.t -> wanted -> listings -> query:string -> unfit list
(** The model of the typed name, where {!items} leaves it out for that. *)

val said_of : listings -> line -> Wire_model_listing.model option
(** What the servers of the accounts said of the model, whether or not the catalog
    knows it. A step can call any of them, so where they differ it is the smallest
    size, and what all of them can do. *)

val found_on : listings -> line -> string list
(** The accounts whose server has a model that the catalog does not know. *)
