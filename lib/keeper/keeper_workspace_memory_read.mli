val handle
  :  keeper_name:string
  -> base_path:string
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t
(** [keeper_name] is the Keeper that asks, and its turn gets what
    {!Keeper_access.check} lets it read of the Keepers the memory came from.
    The reader is captured once and confirmed before returning the result.
    Unreadable facts are left out before counting, searching and listing.
    Their ids answer like missing ids. [view=conflicts] lists the same
    visible pairs or groups as [view=index], without claims or resources.
    Search hits identify the visible World revision and write sequence.
    Search and detail reads report the distinct states of a World fact's
    original ordinary sources. [curator_sources] reports their classification
    from one separately observed reader-visible Curator ledger per page. An
    unreadable ledger gives no evidence. Neither check verifies meaning.
    Bulk inventories, briefings and turn preparation do not open
    the proposing Keepers' stores. The briefing shows the World digest for
    this reader and stays pending when only the Curator ledger exists.
    {!World_memory_types.scrub_fact} shows the Keeper the source fact ids
    of its own proposals only. *)
