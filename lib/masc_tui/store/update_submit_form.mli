(** An inline form that is being submitted: what was typed into it, and the ways
    to send it. An [Error] is what the form says instead of being sent. *)

open Masc_tui_core
open Masc_tui_protocol

type t = { now : Clock.Mono.t; modal : Model.inline_modal_state; m : Model.t }

type sent = (Model.t * Cmd.t list, string) result

(** {1 What was typed} *)

val text : t -> string -> string
(** The field with this key, trimmed. *)

val raw_text : t -> string -> string

val optional_text : t -> string -> string option
(** [None] when it is blank. *)

val priority : t -> string -> (int option, string) result
(** [None] when it is blank. *)

val json_object :
  t -> string -> called:string -> ((string * Yojson.Safe.t) list, string) result
(** A blank field is the empty object. *)

(** {1 What it needs} *)

val required_fields_filled : t -> (unit, string) result
(** Asked before a form is submitted, so a submit function does not look for
    blanks in the fields that {!Modal_form} requires. *)

val require : bool -> string -> (unit, string) result

val expected_workspace :
  t -> before:string -> (Wire_common.expected_workspace, string) result
(** The workspace the server reported. [before] says what waits for it. *)

(** {1 Sending it} *)

val refuse : t -> string -> Model.t * Cmd.t list
(** The form stays open and says why. *)

val warn : t -> Say.t -> sent
(** As {!refuse}, with a toast that says the same. *)

val post : t -> Cmd.post_request -> sent
(** The form stays open, submitting, until the reply. *)

val post_numbered : t -> (int -> Cmd.post_request) -> sent
(** As {!post}, for a reply that names the submission it answers. *)

val close : t -> Say.t -> Model.t
(** Closes the form, with a toast that its request is on the way. It is for a
    request whose reply closes no form. *)

val close_and_post : t -> Say.t -> Cmd.post_request -> sent
