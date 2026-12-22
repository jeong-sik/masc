(** The Slack Web API methods masc's Slack connector calls, and the one
    place it makes their URLs (https://docs.slack.dev/reference/methods). A
    method it does not call has no constructor, so a new call names its
    method here first. Sign in with Slack's token endpoint belongs to the
    login flow ({!Oidc_slack}), not to the connector. *)

type t =
  | Agents_sessions_rename
  | Agents_sessions_set_status
  | Apps_connections_open
  | Assistant_threads_set_suggested_prompts
  | Auth_test
  | Bots_info
  | Chat_append_stream
  | Chat_delete
  | Chat_post_ephemeral
  | Chat_post_message
  | Chat_start_stream
  | Chat_stop_stream
  | Chat_update
  | Conversations_history
  | Conversations_info
  | Conversations_members
  | Conversations_replies
  | Emoji_list
  | Files_complete_upload_external
  | Files_get_upload_url_external
  | Files_info
  | Reactions_add
  | Reactions_remove
  | Usergroups_list
  | Users_conversations
  | Users_info

val name : t -> string
(** Slack's name for the method, such as [chat.postMessage]. *)

val url : t -> string
(** [https://slack.com/api/] followed by {!name}. *)
