(** A Slack message as a Keeper's queue takes it: where the answer goes, whether it may fork, and who wrote it. *)

val slack_conversation_id : channel_id:string -> string

val slack_continuation :
  app:Server_slack_gateway_app.gateway_app -> registration:string option ->
  conversation:Slack_gateway_state.conversation_kind option -> team_id:string option ->
  channel_id:string -> thread_ts:string option -> user_id:string ->
  sender_team_id:string option -> (Keeper_continuation_channel.t, string) result

type writer = Owner_message | Guest_message

val slack_delivery :
  app:Server_slack_gateway_app.gateway_app -> writer:writer -> registration:string option ->
  bot_user_id:string option -> conversation:Slack_gateway_state.conversation_kind option ->
  is_app_mention:bool -> team_id:string option -> channel_id:string ->
  channel_name:string option -> reply_to_thread_ts:string -> user_id:string ->
  sender_team_id:string option -> ts:string ->
  mentions:Masc.Keeper_identity.Keeper_id.t list -> source_has_attachments:bool ->
  attachments:Masc.Keeper_chat_operation_payload.connector_attachment list ->
  (Masc.Gate_keeper_backend.connector_delivery, string) result
