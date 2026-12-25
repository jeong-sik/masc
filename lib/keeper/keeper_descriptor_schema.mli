(** Immutable SDK schemas for descriptor-owned Keeper model definitions.
    Callers retain responsibility for canonical descriptor admission. *)

val for_descriptor :
  Keeper_tool_descriptor.t -> (Agent_core.Types.tool_schema, string) result
(** Derive the sole model name, description and authoritative input schema
    from this descriptor, preserving the bridge's [strict=None]. A descriptor
    with no model projection is rejected.

    A successful schema is reused by physical descriptor identity. Distinct
    records remain distinct even when their IDs match. An Add-on tool keeps one
    descriptor while its worker lives ({!Keeper_lane_addon_descriptor.create}),
    so its schema is built once for that worker and again for the next one.
    No handler, execution environment, owner or serialized string is retained.

    Construction and actual-constructor observation run outside the weak-table
    mutex. Concurrent first callers may construct independently, then return
    the winning published schema. Failed construction is not cached.
    Cache hits emit no constructor span; missing constructor rows therefore
    cannot be interpreted as zero work by the original observer analyzer. *)
