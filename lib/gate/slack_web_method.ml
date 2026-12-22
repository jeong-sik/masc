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

let name = function
  | Agents_sessions_rename -> "agents.sessions.rename"
  | Agents_sessions_set_status -> "agents.sessions.setStatus"
  | Apps_connections_open -> "apps.connections.open"
  | Assistant_threads_set_suggested_prompts -> "assistant.threads.setSuggestedPrompts"
  | Auth_test -> "auth.test"
  | Bots_info -> "bots.info"
  | Chat_append_stream -> "chat.appendStream"
  | Chat_delete -> "chat.delete"
  | Chat_post_ephemeral -> "chat.postEphemeral"
  | Chat_post_message -> "chat.postMessage"
  | Chat_start_stream -> "chat.startStream"
  | Chat_stop_stream -> "chat.stopStream"
  | Chat_update -> "chat.update"
  | Conversations_history -> "conversations.history"
  | Conversations_info -> "conversations.info"
  | Conversations_members -> "conversations.members"
  | Conversations_replies -> "conversations.replies"
  | Emoji_list -> "emoji.list"
  | Files_complete_upload_external -> "files.completeUploadExternal"
  | Files_get_upload_url_external -> "files.getUploadURLExternal"
  | Files_info -> "files.info"
  | Reactions_add -> "reactions.add"
  | Reactions_remove -> "reactions.remove"
  | Usergroups_list -> "usergroups.list"
  | Users_conversations -> "users.conversations"
  | Users_info -> "users.info"
;;

let api_base = "https://slack.com/api/"
let url meth = api_base ^ name meth
