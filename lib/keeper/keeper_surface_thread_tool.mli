open Keeper_meta_contract

val discord_thread_start_channel :
  meta:keeper_meta ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  string option ->
  (string, Keeper_surface_channel.channel_selection_error) result
(** The channel that a thread starts in: the one asked for, else the channel of
    the conversation in hand, else the only bound one. A thread is refused. *)

val handle_surface_start_thread_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> release_post:Keeper_chat_writer.release_post
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t
(** Start a Discord thread from a message ([keeper_surface_start_thread]). *)

val replay_connector_thread_with_outcome :
  config:Workspace.config ->
  meta:keeper_meta ->
  release_post:Keeper_chat_writer.release_post ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  Keeper_surface_thread.thread ->
  Keeper_tool_execution.t
(** Spend the approved grant and start exactly the approved thread, after
    checking again that the channel is bound. *)
