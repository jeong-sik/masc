open Keeper_meta_contract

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
