(** Read one file on one specific live Slack or Discord message. *)
val with_slack_file_details :
  describe:(unit -> (Slack_file_object.t, Slack_rest_client.error) result) ->
  respond:(Slack_file_object.t -> Keeper_tool_execution.t) ->
  Slack_file_object.t -> Keeper_tool_execution.t
(** Resolve incomplete file metadata before rendering the tool response.
    An API failure uses the Slack read error path. *)

val handle :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
  continuation_channel:Keeper_continuation_channel.t option ->
  principal:Outside_text_writer.principal -> args:Yojson.Safe.t ->
  Keeper_tool_execution.t
