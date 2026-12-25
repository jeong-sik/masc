(** Opt-in worker output. Artifact bytes arrive inside the already bounded MCP
    reply; the host hashes and retains them before accepting row references.
    An artifact with ["preserve": true] is also preserved
    ({!Lane_addon_store.preserve}), so its bytes stay when the records of the
    instance that sent them are removed. The other artifacts stay as long as a
    record names them. URI evidence remains a reference and is never fetched
    here. *)
val decode : ?store:Lane_addon_store.t -> Yojson.Safe.t ->
  (Lane_addon_types.output, string) result
