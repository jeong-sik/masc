(** The branches of [Update_http.apply_http_reply] for a Keeper's chat: the queue,
    one operation, the history, its events and a Discord reply.

    Each function takes the payload of one [Msg.http_reply] constructor and is
    named after it without the [Reply_] prefix. *)
open Masc_tui_core
open Masc_tui_protocol

val discord_reply :
  now:Clock.Mono.t ->
  request:Wire_discord_reply.request ->
  workspace:Wire_common.expected_workspace ->
  (Wire_discord_reply.state, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val chat_queue :
  now:Clock.Mono.t ->
  keeper:string ->
  requested_at:Clock.Mono.t ->
  operations:Wire_chat_operations.chat_operation list ->
  running_batch:Wire_chat_operations.running_chat_batch option ->
  (unit, Msg.http_error) result option ->
  Model.t ->
  Model.t * Cmd.t list

val chat_absence :
  now:Clock.Mono.t ->
  keeper:string ->
  operation_id:string ->
  requested_at:Clock.Mono.t ->
  Model.t ->
  Model.t * Cmd.t list

val chat_status :
  now:Clock.Mono.t ->
  keeper:string ->
  operation_id:string ->
  requested_at:Clock.Mono.t ->
  (Wire_chat_operations.chat_operation, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val chat_history :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_chat_history.chat_history_page, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val chat_operation_events :
  now:Clock.Mono.t ->
  keeper:string ->
  operation_id:string ->
  from:Wire_chat_journal.from ->
  (Wire_chat_journal.page, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
