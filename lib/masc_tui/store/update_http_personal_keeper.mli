(** The branches of [Update_http.apply_http_reply] for a person's own Keepers: the
    list, their conversations and turns.

    Each function takes the payload of one [Msg.http_reply] constructor and is
    named after it without the [Reply_] prefix. *)
open Masc_tui_core
open Masc_tui_protocol

val auth_keepers :
  now:Clock.Mono.t ->
  (Wire_personal_keepers.personal_keeper list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val auth_keeper_create :
  now:Clock.Mono.t ->
  keeper_id:string ->
  modal_submission_id:int ->
  (Wire_personal_keepers.made_keeper, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val auth_keeper_assign :
  now:Clock.Mono.t ->
  keeper_id:string ->
  (Wire_personal_keepers.assigned_keeper, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val auth_keeper_conversation :
  now:Clock.Mono.t ->
  keeper_id:string ->
  conversation_id:string option ->
  (Wire_personal_keepers.conversation_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val auth_keeper_conversation_start :
  now:Clock.Mono.t ->
  keeper_id:string ->
  (Wire_personal_keepers.started_conversation, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val auth_keeper_turn :
  now:Clock.Mono.t ->
  keeper_id:string ->
  message:string ->
  (Wire_personal_keepers.turn_answer, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val auth_keeper_conversation_delete :
  now:Clock.Mono.t ->
  keeper_id:string ->
  conversation_id:string ->
  (Wire_personal_keepers.deleted_conversation, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
