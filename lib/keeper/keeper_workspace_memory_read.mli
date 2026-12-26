val handle
  :  keeper_name:string
  -> base_path:string
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t
(** [keeper_name] is the Keeper that asks, and its turn gets what
    {!Keeper_access.check} lets it read of the Keepers the memory came from. What
    came from another Keeper is left out before it is counted, searched or
    listed, its id is not found, and the briefing is [withheld] while it covers
    any of it. {!World_memory_types.scrub_fact} shows the Keeper the source fact
    ids of its own proposals only. *)
