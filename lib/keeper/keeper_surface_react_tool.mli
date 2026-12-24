open Keeper_meta_contract

val handle_surface_react_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t
(** [keeper_surface_react]: one emoji reaction on a Discord message in a bound
    channel or a thread under one, or on a Slack message in a channel or DM
    the Keeper's own app belongs to ([reactions.add]). It does not end the
    turn. *)

val replay_connector_reaction_with_outcome :
  config:Workspace.config ->
  meta:keeper_meta ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  Keeper_surface_reaction.reaction ->
  Keeper_tool_execution.t
(** Spend the approved grant and add exactly the approved reaction, after
    checking again that the channel is bound. *)

val replay_connector_reaction_with_sender :
  config:Workspace.config ->
  meta:keeper_meta ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  discord_react:(authorize:Discord_rest_client.authorization ->
                 channel_id:Discord_rest_client.snowflake ->
                 message_id:Discord_rest_client.snowflake ->
                 emoji:Discord_rest_client.reaction_emoji ->
                 (unit, Channel_gate_discord_state.send_error) result) ->
  Keeper_surface_reaction.reaction ->
  Keeper_tool_execution.t
(** Replay through the Gate with the Discord request replaced. The sender
    receives the same per-attempt authorization as the REST client. *)

val resolve_reaction :
  meta:keeper_meta ->
  continuation_channel:Keeper_continuation_channel.t option ->
  args:Yojson.Safe.t ->
  (Keeper_surface_reaction.reaction, Keeper_tool_execution.t) result
