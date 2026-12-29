val record : keeper_name:string -> Workspace_memory_ledger.observation -> unit
(** Set the observing Keeper's gauges from one ledger observation: the visible
    claim count, and the byte size of the briefing when the observation has
    one. Without a briefing the size gauge stays at the last one measured, and
    a missing or unavailable ledger sets nothing. *)
