(** Read one file on one specific live Slack or Discord message.
    [video_poster=true] explicitly requests the video's first frame.
    This option never expands access to an upload. *)
val with_slack_file_details :
  inspect:(unit -> (Keeper_slack_inbound_files.inspection,
                    Keeper_slack_inbound_files.inspection_error) result) ->
  respond:(metadata:Yojson.Safe.t -> Outside_text_writer.identity ->
    (authorize_writer:(unit -> bool) ->
      (Keeper_chat_store.attachment, Tool_args.error_code * string) result) ->
    Keeper_tool_execution.t) ->
  Keeper_tool_execution.t
(** Bind a file's creator to the exact details used for its download.
    An API failure uses the Slack read error path. *)

val handle :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
  continuation_channel:Keeper_continuation_channel.t option ->
  principal:Outside_text_writer.principal -> args:Yojson.Safe.t ->
  Keeper_tool_execution.t
