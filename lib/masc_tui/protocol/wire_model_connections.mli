(** What can be connected to MASC, GraphQL [Query.modelConnections]: the
    logins, keys and servers this computer has already, and every service there
    is. *)

open Wire_models

type source =
  | Own_login of { variable : string option }
      (** Of the person who runs the server. With a [variable] the client goes by
          what that variable of the server holds, and by no login. *)
  | Kept_login of string
      (** Signed in to through MASC, and no account is on it. *)
  | Environment of string  (** The variable that holds the key. *)
  | Local_server  (** A model server of this computer answered. *)

type found = {
  service : string;
  label : string;
  source : source;
  login : string option;
  same_login_as : string list;
      (** The accounts that are connected on the same login. *)
}

type way =
  | Login  (** The server opens the login of the client. *)
  | Terminal of string  (** The person signs in with this command. *)
  | Key
  | Open  (** Nothing is asked. *)

type suggestion = {
  model : string;
  effort : effort option;
}

type service = {
  name : string;
  label : string;
  billing : billing;
  way : way;
  installed : bool option;  (** [None] when it needs no client here. *)
  misdirected_accounts : string list;
      (** Those that are on and whose own command finds no program. *)
  page : Masc_tui_core.External_url.t option;
      (** How to install the client, or where a key is made, when a browser can go
          there. *)
  connected : int;
  takes_another : bool;
  suggested : suggestion option;
      (** What to call first while no order calls the service. *)
  offers : offer list;
}

type connectable =
  | Service of service
  | Own_server of { connected : int }  (** Connected by its address. *)

type t = {
  found : found list;
  connectable : connectable list;  (** As the server lists them. *)
}

val path : string
val decode : Yojson.Safe.t -> (t, string) result
