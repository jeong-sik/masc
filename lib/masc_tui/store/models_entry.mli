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

type delivery =
  | Ready_for_input
  | Awaiting_admission of Wire_setup_login.setup_login_input
  | Awaiting_delivery
  | Admission_unknown

type login = {
  sequence : int;
  delivery : delivery;
  attempt : int;  (** The number the app gave this login. *)
  target : Wire_model_login.into;  (** Kept for both live and recovered completions. *)
  started : Wire_setup_login.setup_login_receipt option;  (** Unknown until the server has begun it. *)
  address : External_url.t option;  (** Where the person signs in. *)
  code : string option;  (** What the page there asks for. *)
  written : string;  (** The end of what the client wrote. *)
  text : string;  (** What the person writes for the client. *)
  failed : Say.t option;  (** Why it ended without anybody in. *)
}

type way =
  | Key of { text : string; page : External_url.t option; attempt : int option }
      (** [page] is where a key is made. [attempt] is the number the key of a
          connected account went out with, until its answer comes. *)
  | Command of string
      (** The person runs it in another terminal, and says when it is done. *)
  | Login of login

type t = {
  into : into;
  way : way;
}

val key : page:External_url.t option -> into -> t
val command : string -> into -> t
val login :
  settings:Wire_models.t option -> attempt:int -> into -> (t * Wire_model_login.into) option
(** A missing account is not a selection of the default keyring. *)

val still_selected : Wire_models.t option -> login -> bool
(** The same account and scope on the same revision as the start request. *)

val joining : fresh -> Wire_models_write.way_in -> Models_save.joining

(** {1 Writing} *)

val takes_text : t -> bool

val awaits_login : t -> bool
(** A login takes text, for whatever its client may ask, and nothing is written
    there. *)

val type_text : string -> t -> t
val backspace : t -> t

val paste : string -> t -> t
(** A key takes the place of the one that is there. *)

val sent : int option -> t -> t
(** The number the key goes out with, or [None] once it is answered. Nothing is
    written meanwhile. *)

val sent_input : Wire_setup_login.setup_login_input -> login -> login
(** Hold one input until refusal or a delivery event on this login. *)

val not_taken : Wire_setup_login.setup_login_input -> login -> login
(** Restore a rejected line only while its field is still empty. *)

(** {1 What the server says of a login} *)

val named : Wire_setup_login.setup_login_receipt -> login -> login
(** The running receipt for the account this login belongs to. *)

val wrote : is_screen:bool -> string -> login -> login
(** A whole screen takes the place of what stood there before, unless it is
    blank. *)

val shown : login -> string list
(** The last lines the client wrote that are not blank. *)

val with_page : External_url.t option -> t -> t
(** Where a key is made, for an entry that asks for one. *)

val page_of : t -> External_url.t option
(** The page a person needs: where a key is made, or where to sign in. *)

val page : address:External_url.t option -> code:string option -> login -> login
(** Remember a link without opening it. The address supplied with a
    device code takes precedence over an earlier link. *)

val failed : Say.t -> login -> login
