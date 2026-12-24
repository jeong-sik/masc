(** Sends one approved post to the dashboard's connectors: Discord, Slack,
    Telegram or iMessage. The Gate judges the exact request, and the message
    that went out is kept in the Keeper's conversation.

    [release_post] is asked about every text for the conversation of
    [continuation_channel]. A Telegram or iMessage post goes out without it,
    since no cable answers those channels. It is asked after the Gate, or, when
    the call brings its approval, before that approval is spent. An [Error]
    sends nothing and the Keeper reads why. *)

open Keeper_meta_contract

val replay_connector_post_with_outcome :
  config:Workspace.config ->
  meta:keeper_meta ->
  release_post:Keeper_chat_writer.release_post ->
  ?turn_ref:Ids.Turn_ref.t ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  Keeper_connector_post_replay.connector_post_replay ->
  Keeper_tool_execution.t
(** Spend the approved connector grant and send its exact durable request.
    This is the producer-owned continuation for connector posts; it does not
    ask the model to copy a potentially large approved payload. The approval
    does not stand in for the answer cable: [release_post] is asked before a
    text goes into the conversation of [continuation_channel]. *)

module For_testing : sig
  val replay_connector_post_with_senders :
    config:Workspace.config ->
    meta:keeper_meta ->
    ?release_post:Keeper_chat_writer.release_post ->
    ?turn_ref:Ids.Turn_ref.t ->
    ?continuation_channel:Keeper_continuation_channel.t ->
    ?gate_grant:Keeper_gate.cycle_grant ->
    ?discord_document_send:
      (on_file_post:(string Connector_laws.upload_status -> unit) ->
       Discord_rest_client.document -> (string, Channel_gate_discord_state.send_error) result) ->
    ?discord_send:
      (channel_id:string ->
       content:string ->
       reply_to_message_id:string option ->
       mention_user_ids:string list ->
       attachments:Channel_gate_discord_state.post_attachments option ->
       on_posted:(string -> unit) ->
       on_file_post:(string Connector_laws.upload_status -> unit) ->
       (string, Channel_gate_discord_state.post_error) result) ->
    ?slack_send:
      (thread_ts:string option ->
       channel:string ->
       content:string ->
       blocks:Yojson.Safe.t list ->
       mention_user_ids:string list ->
       (string option, Keeper_chat_slack_post.error) result) ->
    ?slack_question_edit:Keeper_ask_slack_message.edit ->
    ?slack_files_send:
      (channel_id:string ->
       thread_ts:string option ->
       message:Slack_rest_client.upload_message ->
       files:Slack_rest_client.upload_file_spec list ->
       (string list, Keeper_chat_slack_post.error) result) ->
    Keeper_connector_post_replay.connector_post_replay ->
    Keeper_tool_execution.t
  (** Discord senders report text chunks via [on_posted]. Only the final
      document request calls [on_file_post], following the attempt and
      response callbacks of {!Discord_rest_client.post_document}. Without
      [release_post] no cable holds the text. *)
end
