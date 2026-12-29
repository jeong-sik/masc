type origin =
  | Connector_attention

type t = {
  origin : origin;
  channel : string;
  workspace_id : string option;
  user_id : string option;
  user_name : string option;
  authority : Keeper_chat_types.speaker_authority;
  writers : Outside_text_writer.identity list;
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

let writers_of (item : Keeper_external_attention.item) =
  match item.conversation.surface, item.actor.actor_id with
  | Keeper_external_attention.Slack _, (Some (_ : string) | None) ->
    Slack_message_admission.writers item
  | Keeper_external_attention.Discord _, Some user -> [ Outside_text_laws.Discord_account user ]
  | Keeper_external_attention.Discord _, None -> [ Outside_text_laws.Unknown_writer ]
  | ( ( Keeper_external_attention.Dashboard _
      | Keeper_external_attention.Webhook _
      | Keeper_external_attention.Agent
      | Keeper_external_attention.Broadcast
      | Keeper_external_attention.Gate _ )
    , (Some (_ : string) | None) ) ->
    [ Outside_text_laws.Unknown_writer ]
;;

let of_external_attention (item : Keeper_external_attention.item) =
  { origin = Connector_attention
  ; channel = item.source_label
  ; workspace_id = workspace_id_of_surface item.conversation.surface
  ; user_id = item.actor.actor_id
  ; user_name = item.actor.display_name
  ; authority = item.actor.authority
  ; writers = writers_of item
  ; content = item.content_preview
  }
;;
