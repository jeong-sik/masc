(** What the tool blob sweep reads. Each name comes from [Masc_entry] or
    [Dated_jsonl.Store.Root], and this module does not build while one of them
    has no class.

    Stores whose files hold references the scan does not read stay
    unclassified, as do names no code makes. A sweep record that names an
    unclassified entry has no deletable blob. *)

val scope : Tool_blob_maintenance.scope

val for_registry : Exact_lane_run_registry.t -> Tool_blob_maintenance.scope
(** The server scope bound to a particular run registry. {!scope} resolves
    the server's installed registry when the payload scan begins. *)
