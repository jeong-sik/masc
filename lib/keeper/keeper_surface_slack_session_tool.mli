open Keeper_meta_contract

val handle_surface_slack_session_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> release_post:Keeper_chat_writer.release_post
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t
(** Rename or close a Slack agent session ([keeper_surface_slack_session]). *)

val replay_connector_slack_session_with_outcome :
  config:Workspace.config ->
  meta:keeper_meta ->
  release_post:Keeper_chat_writer.release_post ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  Keeper_surface_slack_session.session_control ->
  Keeper_tool_execution.t
(** Spend the approved grant and apply exactly the approved Slack session
    rename or close, after checking again that the channel is reachable. *)

val resolve_slack_session :
  config:Workspace.config ->
  meta:keeper_meta ->
  continuation_channel:Keeper_continuation_channel.t option ->
  args:Yojson.Safe.t ->
  (Keeper_surface_slack_session.session_control, Keeper_tool_execution.t) result

module For_testing : sig
  val replay_connector_slack_session_with_exec :
    config:Workspace.config ->
    meta:keeper_meta ->
    ?release_post:Keeper_chat_writer.release_post ->
    ?continuation_channel:Keeper_continuation_channel.t ->
    exec:
      (token:string ->
       Keeper_surface_slack_session.session_control ->
       (unit, Slack_chat_stream.error) result) ->
    Keeper_surface_slack_session.session_control ->
    Keeper_tool_execution.t
end
