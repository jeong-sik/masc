(** The Models screen in the app: when its settings are read, how its requests
    are sent, and what the answers do. What the screen holds is
    {!Models_store}. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

val changed : Model.t -> Model.t * Cmd.t list
(** Something the settings show moved on the server. They are read again now
    when the screen is in front, and when it is opened next otherwise. *)

val reached_again : Model.t -> Model.t * Cmd.t list
(** The stream to the server is back. The settings are read again when they could not
    be read before that. *)

val wake : Model.t -> Model.t * Cmd.t list
(** Reads the settings once when something that rests is due back. No notice
    comes then. *)

val arrived :
  now:Clock.Mono.t ->
  generation:int ->
  (Wire_models.t, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
(** The settings were read, or could not be. *)

val answered :
  now:Clock.Mono.t ->
  (Wire_models_answer.answer, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
(** The server answered the last change. *)

(** {1 Connecting an account} *)

val connections :
  now:Clock.Mono.t ->
  (Wire_model_connections.t, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val key_settings :
  now:Clock.Mono.t ->
  attempt:int -> before:string ->
  (Wire_models.t, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val key_replaced :
  now:Clock.Mono.t ->
  revision:string ->
  attempt:int ->
  (Runtime_commit_wire.Credential.t, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val login_took :
  attempt:int -> login:string -> sequence:int ->
  (unit, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val login_stopped :
  now:Clock.Mono.t -> attempt:int ->
  (unit, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
(** Admission of a stop request cannot prove the login ended. *)

val login_known :
  now:Clock.Mono.t ->
  attempt:int ->
  login:string ->
  (Wire_model_login.state, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
(** How a login ended whose end was not told. *)

val login_removed :
  now:Clock.Mono.t ->
  attempt:int ->
  (Wire_model_kept_login.removed, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
(** A login no account was on is gone, or could not be removed. *)

val told :
  now:Clock.Mono.t -> attempt:int -> Msg.models_news -> Model.t -> Model.t * Cmd.t list
(** What came over the stream of a login, or of asking for an answer. *)

val listed :
  now:Clock.Mono.t ->
  request:Wire_model_listing.request ->
  (Wire_model_listing.answer, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
(** Which models the server of an account has. *)

(** {1 The rest} *)

val in_workspace : Wire_common.workspace_identity -> Model.t -> Model.t
(** The server said which workspace it runs. *)

val lost : Model.t -> Model.t
(** The connection is another one. An answer to what was sent on the old one
    never comes. *)

val press : Keymap.Input.key_event -> Model.t -> (Model.t * Cmd.t list) option
(** [None] when the screen does not take the key. *)

type pasted =
  | Not_here  (** Nothing is open over the list, or another field is written in. *)
  | Here of Model.t
      (** In the field that is open. Without one it goes nowhere and the screen says
          so: what was copied can be a key. *)

val paste : string -> Model.t -> pasted
