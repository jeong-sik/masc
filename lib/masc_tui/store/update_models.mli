(** The Models screen in the app: when its settings are read, how its changes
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

val in_workspace : Wire_common.workspace_identity -> Model.t -> Model.t
(** The server said which workspace it runs. *)

val lost : Model.t -> Model.t
(** The connection is another one. An answer to a change sent on the old one
    never comes. *)

val press : Keymap.Input.key_event -> Model.t -> (Model.t * Cmd.t list) option
(** [None] when the screen does not take the key. *)

type pasted =
  | Not_here  (** Nothing is open over the list, or another field is written in. *)
  | Here of Model.t
      (** In the field that is open. Without one it goes nowhere and the screen says
          so: what was copied can be a key. *)

val paste : string -> Model.t -> pasted
