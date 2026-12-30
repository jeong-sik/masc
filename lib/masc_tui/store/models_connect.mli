(** Connecting an account on the Models screen: what there is to connect, where
    it is called from, and what is asked before it can be. *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models

type known =
  | Here of Wire_model_connections.found  (** Nothing more is asked. *)
  | Listed of Wire_model_connections.service

type item =
  | Known of known
  | Own_server of { connected : int }  (** One the catalog does not know. *)

type kept = {
  found : Wire_model_connections.found;
  id : string;  (** The login, as the server names it. *)
}
(** A login that stayed here when its account was taken out. *)

type choosing = {
  query : string;
  cursor : int;
}

type place =
  | Order of string
  | No_order  (** It is only connected. *)

type placing = {
  from : choosing;
  known : known;
  model : Wire_model_connections.suggestion;
  chosen : place option;
}
(** Where the new account is called from. It is asked while no order would call
    it. *)

type field =
  | Address
  | Label
  | Key

type own = {
  from : choosing;
  address : string;
  label : string;
  key : string;
  field : field;
}

type page =
  | Choosing of choosing
  | Placing of placing
  | Own of own

type t =
  | Reading of string option  (** The service whose line it opens on. *)
  | Unread of Say.t
  | Open of { connections : Wire_model_connections.t; page : page }

val read : ?service:string -> Wire_model_connections.t -> t
(** The whole list, on the line of this service, or else on the first. *)

(** {1 What there is} *)

val items : Wire_model_connections.t -> query:string -> item list
(** What is here already first, and then as the server lists them. *)

val current : Wire_model_connections.t -> choosing -> item option
val kept : item -> kept option
val own_server : Say.t

(** {1 What choosing one leads to} *)

type next =
  | Page of page
  | Joins of Models_save.joining  (** Nothing more has to be known. *)
  | Enters of Models_entry.t
  | Signs_in of Models_entry.fresh
  | Not_here of { label : string; page : External_url.t option }
      (** The client is not on this computer. [page] says how to install it. *)
  | Only_one of string
      (** The client of this service keeps one login, and an account is on
          it. *)
  | Misdirected of { service : Wire_model_connections.service; account : string }
      (** The same, but the command of that account finds no program. *)
  | Already_here

val next : Wire_models.t -> Wire_model_connections.t -> choosing -> item -> next

val calling_account : Wire_models.t -> string -> Wire_models_write.owner list
(** Every order, job with its own steps, and media seat that calls this account, once. *)

val confirmed :
  Wire_models.t ->
  account:string ->
  target:[ `Service of string | `Label of string ] ->
  places:Wire_models_answer.places ->
  saved_as:string ->
  service option
(** The service of the single account matching a save and the settings it left. *)

val callers : Wire_models.t -> string -> order list
(** The orders that call whichever account of the service answers, and so a new
    one too. *)

val orders : Wire_models.t -> order list
(** Where a new account can be called from, the default first. *)

val places : Wire_models.t -> place list
(** Each of {!orders}, and then none. *)

val place : Wire_models.t -> placing -> place option
(** The one that is chosen. [None] when that order is gone. *)

val models :
  Wire_model_connections.t -> placing -> Wire_model_connections.suggestion list
(** The suggested one, and the others of the service an order can call. *)

val size_of : Wire_model_connections.t -> placing -> int option
(** How much the model reads. [None] when nobody says. *)

val placed : Wire_models.t -> Wire_model_connections.t -> placing -> next option
(** [None] while no place is chosen. *)

type address =
  | Not_written
  | Not_read  (** It is no address of the web. *)
  | Holds_a_password
      (** The settings show the address to everybody, so it is not sent. *)
  | At of string
      (** Its host with the port, which is what the account is called unless a
          person says otherwise. *)

val address_of : own -> address

val own_joining : own -> Models_save.joining option
(** [None] until there is an address to connect. *)

val key_page :
  Wire_models.t -> Wire_model_connections.t -> string -> External_url.t option
(** Where the keys of this account are made. [None] for a server a person
    connected by its address, which is not listed. *)

(** {1 Writing and moving} *)

val takes_text : t -> bool
val type_text : string -> t -> t
val backspace : t -> t

val paste : string -> t -> t
(** A key takes the place of the one that is there. Anything else is written after
    it. *)

val move : Wire_models.t -> int -> t -> t
val turn_model : int -> t -> t
val turn_field : int -> t -> t
val on_field : field -> t -> t
