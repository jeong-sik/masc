(** The branches of [Update_http.apply_http_reply] for the confirmation of a Goal.

    Each function takes the payload of one [Msg.http_reply] constructor and is
    named after it without the [Reply_] prefix. *)
open Masc_tui_core
open Masc_tui_protocol

val goal_confirmation :
  now:Clock.Mono.t ->
  goal_id:string ->
  read_id:int ->
  (Wire_goal_confirmation.standing, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
(** Puts what proves the Goal, or why that could not be read, in the open dialog
    that issued [read_id]. A stale reply cannot replace a newer proof. *)
