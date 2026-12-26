val record : Workspace_memory_ledger.observation -> unit
(** Set the workspace gauges from one ledger observation: the classified
    claim count, and the byte size of the briefing when the observation has
    one. Without a briefing the size gauge stays at the last one measured, and
    a missing or unavailable ledger sets nothing. Neither gauge has labels:
    both values belong to the workspace. *)
