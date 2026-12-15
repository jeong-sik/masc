(** Keeper-only fork operations. The handler obtains identity, route and
    tool-use identity from the enclosing turn, never from model arguments. *)
val handle :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
  source_context:Keeper_tool_call_log_context.turn_context option ->
  continuation_channel:Keeper_continuation_channel.t option ->
  tool_use_id:string option -> turn_ref:Ids.Turn_ref.t option -> trace_id:string option ->
  name:string -> args:Yojson.Safe.t -> Keeper_tool_execution.t
