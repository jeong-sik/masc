type origin =
  | Connector_attention

type t = {
  origin : origin;
  channel : string;
  workspace_id : string option;
  user_id : string option;
  user_name : string option;
  authority : Keeper_chat_types.speaker_authority;
  writer : Outside_text_writer.identity;
  content : string;
}

let origin_to_string = function
  | Connector_attention -> "connector_attention"
;;

let workspace_id_of_surface = function
  | Keeper_external_attention.Discord { guild_id; _ } -> guild_id
  | Keeper_external_attention.Slack { team_id; _ } -> team_id
  | Keeper_external_attention.Dashboard _
  | Keeper_external_attention.Webhook _
  | Keeper_external_attention.Agent
  | Keeper_external_attention.Broadcast
  | Keeper_external_attention.Gate _ -> None
;;

let of_external_attention (item : Keeper_external_attention.item) =
  { origin = Connector_attention
  ; channel = item.source_label
  ; workspace_id = workspace_id_of_surface item.conversation.surface
  ; user_id = item.actor.actor_id
  ; user_name = item.actor.display_name
  ; authority = item.actor.authority
  ; writer = Slack_message_admission.writer item
  ; content = item.content_preview
  }
;;
