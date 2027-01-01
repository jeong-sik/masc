(** What the model of a chat request's turn reads beside the person's message. *)

val recent_conversation :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  goes_on:bool ->
  Keeper_invocation_contract.direct_message ->
  Keeper_world_observation_message_scope.recent_direct_line list
(** The latest lines of the owner's conversation, read once so that the lines
    shown are the lines whose writers go on the session record. A request on its
    first run gets its own words beside them, so its rows are left out. One that
    [goes_on] finds them here. A dashboard request can also see missing
    quotes from that person's preceding exchange, marked separately from
    the latest lines. A request from a connector gets none. *)

type t =
  { turn_group : Keeper_declared_instructions.turn_group
  ; skill_snapshot : Skill_catalog_snapshot.t
  ; tool_authority : Keeper_turn_tool_authority.t
  ; world_observation : Keeper_world_observation.world_observation
  ; write : unit -> Keeper_agent_run.turn_prompt
  }

val observe :
  config:Workspace.config ->
  preview:Keeper_turn_preview.writer ->
  input_source:Keeper_direct_input_source.t ->
  turn_instructions:string option ->
  recent_conversation:Keeper_world_observation_message_scope.recent_direct_line list ->
  reply_route:Keeper_continuation_channel.t option ->
  Keeper_direct_turn_start.t ->
  t
(** Read what the turn shows once: every attempt of the turn is given the same
    observations. What a connector's sender said lately is added to the first
    run of a request, for a runtime that takes context for one request only. *)
