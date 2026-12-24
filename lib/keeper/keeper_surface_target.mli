val surface_target :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  continuation_channel:Keeper_continuation_channel.t option ->
  args:Yojson.Safe.t ->
  [ `Post | `Reaction | `Slack_session ] ->
  ( [ `Target of Keeper_surface_post.post_target | `Slack_message of string * string ]
  , Keeper_tool_execution.t )
  result
(** Destination from the handler's own argument, binding and channel checks,
    before reaching the Gate or a remote service. Slack reactions address a
    message rather than a thread. [Error] preserves the handler refusal. *)
