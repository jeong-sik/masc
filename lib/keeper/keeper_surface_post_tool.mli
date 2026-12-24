(** [keeper_surface_post]: one post to the dashboard or to a connector. *)

open Keeper_meta_contract

val surface_post_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> release_post:Keeper_chat_writer.release_post
  -> ?turn_ref:Ids.Turn_ref.t
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> ?ask:Keeper_ask.ask
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t
(** Dashboard posts retain the original invocation's outer Keeper [turn_ref].
    [None] means the caller has no turn context; metadata is not used to infer
    one. Connector delivery authority and the post's terminal receipt are
    independent of this transcript provenance.

    Only a question masc itself posts brings [ask]. *)

val with_surface_post :
  reject:(Keeper_tool_execution.t -> 'result) ->
  resolved:
    (Keeper_surface_post.post_target ->
     (release_post:Keeper_chat_writer.release_post -> Keeper_tool_execution.t) ->
     'result) ->
  config:Workspace.config ->
  meta:keeper_meta ->
  ?turn_ref:Ids.Turn_ref.t ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  ?ask:Keeper_ask.ask ->
  args:Yojson.Safe.t ->
  unit ->
  'result
(** Reads the arguments down to the exact post, and hands [resolved] its target
    and the send. *)
