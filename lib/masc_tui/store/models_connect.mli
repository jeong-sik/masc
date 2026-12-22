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

type placing = {
  from : choosing;
  known : known;
  model : Wire_model_connections.suggestion;
  cursor : int;  (** In {!orders}. After the last of them it is no order. *)
}
(** Where the new account is called from. It is asked while no order calls its
    service. *)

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

type aim =
  | New_account
  | Into of string
      (** An account that is connected, which somebody has to get into again. *)

type t =
  | Reading of aim
  | Unread of { aim : aim; why : Say.t }
  | Open of { connections : Wire_model_connections.t; page : page }

val read : Wire_model_connections.t -> t
(** The whole list, on its first line. *)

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
  | Not_here of { label : string; page : string option }
      (** The client is not on this computer. [page] says how to install it. *)
  | Only_one of string
      (** The client of this service keeps one login, and an account is on
          it. *)
  | Already_here

val next : Wire_models.t -> Wire_model_connections.t -> choosing -> item -> next

val orders : Wire_models.t -> order list
(** Where a new account can be called from, the default first. *)

val models :
  Wire_model_connections.t -> placing -> Wire_model_connections.suggestion list
(** The suggested one, and the others of the service an order can call. *)

val placed : Wire_models.t -> Wire_model_connections.t -> placing -> next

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

type again =
  | Through of Models_entry.t
  | By_login  (** The server opens the login of the client. *)

val again : Wire_models.t -> Wire_model_connections.t -> string -> again

(** {1 Writing and moving} *)

val follow : before:Wire_models.t -> after:Wire_models.t -> t -> t
(** Stays on the same order when the settings are read again. *)

val takes_text : t -> bool
val type_text : string -> t -> t
val backspace : t -> t
val move : Wire_models.t -> int -> t -> t
val turn_model : int -> t -> t
val turn_field : int -> t -> t
val on_field : field -> t -> t
val without_key : t -> t
