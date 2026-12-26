(** One turn read from its event bus and shown in Slack.

    {!Keeper_chat_slack_live} shows the run while it works, and
    {!Keeper_chat_slack_answer} writes its last message. This module decides
    which event reaches which of them, and how the turn ends: finished, failed,
    closed without a terminal event, or interrupted. The Slack calls are all
    given. {!Keeper_chat_slack.adapter_loop} gives the real ones, and documents
    what the channel sees. *)

val run :
  keeper_name:string ->
  mentionable:string list ->
  ?extra_mentionable:(unit -> string list) ->
  events:Keeper_chat_events.t ->
  ?stream_transport:
    (on_post:(Slack_rest_client.post_state -> unit) ->
     on_stop_post:(Slack_rest_client.post_state -> unit) ->
     Keeper_chat_slack_stream.stream_transport) ->
  send_plain:
    (on_post:(Slack_rest_client.post_state -> unit) ->
     content:string ->
     (unit, Keeper_chat_slack_post.error) result) ->
  send_blocks:
    (on_post:(Slack_rest_client.post_state -> unit) ->
     content:string ->
     blocks:Yojson.Safe.t list ->
     (unit, Keeper_chat_slack_post.error) result) ->
  approval_pending:(tool_call_id:string -> approval_id:string -> bool) ->
  post_approval:(pending:(unit -> bool) -> Keeper_chat_slack_questions.poster option) ->
  ?update_approval:Keeper_chat_slack_questions.editor ->
  ?approval_context:Keeper_chat_slack_approval.approval_context ->
  ?set_activity_status:
    (status:Keeper_chat_slack_post.session_status ->
     (unit, Keeper_chat_slack_post.error) result) ->
  ?session_turn:Slack_session_turn.t ->
  ?now:(unit -> float) ->
  ?base_path:string ->
  ?upload_files:Keeper_chat_slack_media.share ->
  ?prepare_media:
    (base_path:string ->
     keeper_name:string ->
     Keeper_chat_reply_media.batch ->
     Keeper_chat_reply_media.preparation) ->
  ?base_url:string ->
  ?release_reply:(Keeper_chat_slack_release.reply -> (unit, string) result) ->
  ?on_upload:(Connector_upload.t -> unit) ->
  ?on_visible_reply:
    (answer:Ids.Turn_ref.t option -> (unit, Connector_laws.failed_reply) result -> unit) ->
  ?on_send_result:((unit, Keeper_chat_slack_post.error) result -> unit) ->
  unit ->
  unit
(** Read [events] until the run finishes or fails, or the bus closes.
    Cancellation settles what the channel may have seen, stops the stream and
    propagates.

    With [release_reply] only the reply that it approves reaches the channel, so
    the stream, the session status and the approval cards given here are not
    used. *)
