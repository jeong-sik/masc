(** Read one file on one specific live Slack or Discord message. *)
val handle :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
  continuation_channel:Keeper_continuation_channel.t option ->
  principal:Outside_text_writer.principal -> args:Yojson.Safe.t ->
  Keeper_tool_execution.t
