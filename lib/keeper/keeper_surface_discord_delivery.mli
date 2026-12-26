(** A post to Discord before it is sent: where it goes and what goes out. *)

type discord_post_destination =
  { guild_id : string option
  ; parent_channel_id : string option
  ; thread_id : string option
  ; conversation_id : string option
  ; current : Discord_rest_client.authorization
        (** Whether the destination is still the one read before the post. *)
  }

val discord_post_destination :
  base_path:string ->
  keeper_name:string ->
  continuation_channel:Keeper_continuation_channel.t option ->
  channel_id:string ->
  discord_post_destination

type discord_delivery =
  | Ordinary of string * Channel_gate_discord_state.post_attachments option
  | Presentation of
      Discord_document.t
      * Discord_rest_client.document
      * (Agent_core_sha256.t * Discord_rest_client.upload) list

val prepare_discord_delivery :
  base_path:string ->
  channel_id:string ->
  reply_to_message_id:string option ->
  content:string ->
  files:Keeper_surface_post.discord_files ->
  Keeper_connector_post_replay.connector_post_replay ->
  (discord_delivery, string) result

val release_discord_delivery :
  release_post:Keeper_chat_writer.release_post ->
  Keeper_continuation_channel.t option ->
  content:string ->
  mention_user_ids:string list ->
  discord_delivery ->
  (unit, Keeper_tool_execution.t) result

val sent_file :
  name:string -> title:string option -> media_type:string -> bytes:int ->
  Keeper_chat_review.part
