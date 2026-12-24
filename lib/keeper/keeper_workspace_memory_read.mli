val handle
  :  keeper_name:string
  -> base_path:string
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t
(** [keeper_name] is the Keeper that asks: {!World_memory_types.scrub_fact}
    shows it the source fact ids of its own proposals only. *)
