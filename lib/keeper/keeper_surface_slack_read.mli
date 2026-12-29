(** Live reads of Slack: a thread, a channel's messages, the workspace's
    emojis. *)

open Keeper_meta_contract

val names_slack : string option -> bool
(** Whether a call's [surface] word means Slack. *)

val slack_read_error : what:string -> Slack_rest_client.error -> Keeper_tool_execution.t

val message_writer :
  base_dir:string -> token:string -> authorize:(unit -> bool) ->
  Slack_rest_client.history_message -> Outside_text_writer.identity
(** Resolve one message's writer under the same bound lookup as a page. *)

val with_slack_read :
  keeper:string ->
  continuation_channel:Keeper_continuation_channel.t option ->
  what:string ->
  (token:string -> authorize:(unit -> bool) -> Keeper_tool_execution.t) ->
  Keeper_tool_execution.t
(** Reads while this Keeper may read Slack, and drops the result when that
    ended during the read. *)

val handle_slack_thread_read :
  base_dir:string ->
  meta:keeper_meta ->
  continuation_channel:Keeper_continuation_channel.t option ->
  principal:Outside_text_writer.principal ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t

val handle_slack_channel_read :
  base_dir:string ->
  meta:keeper_meta ->
  continuation_channel:Keeper_continuation_channel.t option ->
  principal:Outside_text_writer.principal ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t

val handle_slack_emoji_read :
  meta:keeper_meta ->
  continuation_channel:Keeper_continuation_channel.t option ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
