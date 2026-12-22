(** Getting into an account on the Models screen: with a key, with a command in
    another terminal, or through the login the server opens. *)

open Masc_tui_core
open Masc_tui_protocol

type fresh = {
  service : string;
  label : string;
  call : Wire_models_write.first_call option;
  suggested : Wire_model_connections.suggestion option;
}
(** An account of this service, which is connected once somebody is in. *)

type into =
  | New of fresh
  | Again of string  (** An account that is connected. *)

type login = {
  attempt : int;  (** The number the app gave this login. *)
  id : string option;  (** Unknown until the server has begun it. *)
  address : string option;  (** Where the person signs in. *)
  code : string option;  (** What the page there asks for. *)
  written : string;  (** The end of what the client wrote. *)
  text : string;  (** What the person writes for the client. *)
  failed : Say.t option;  (** Why it ended without anybody in. *)
}

type way =
  | Key of { text : string; page : string option; is_sent : bool }
      (** [page] is where a key is made. *)
  | Command of string
      (** The person runs it in another terminal, and says when it is done. *)
  | Login of login

type t = {
  into : into;
  way : way;
}

val key : page:string option -> into -> t
val command : string -> into -> t
val login : attempt:int -> into -> t

val joining : fresh -> Wire_models_write.way_in -> Models_save.joining

(** {1 Writing} *)

val takes_text : t -> bool

val awaits_login : t -> bool
(** A login takes text, for whatever its client may ask, and nothing is written
    there. *)

val type_text : string -> t -> t
val backspace : t -> t
val without_text : t -> t

val sent : bool -> t -> t
(** Whether the key is on its way. Nothing is written meanwhile. *)

(** {1 What the server says of a login} *)

val named : string -> login -> login
(** Its id. *)

val wrote : is_screen:bool -> string -> login -> login
(** A whole screen takes the place of what stood there before, unless it is
    blank. *)

val shown : login -> string list
(** The last lines the client wrote that are not blank. *)

val page_of : t -> string option
(** The page a person needs: where a key is made, or where to sign in. *)

val page : address:string option -> code:string option -> login -> login
(** Where to sign in. The first address stays: a client can write it again in
    part. *)

val failed : Say.t -> login -> login
