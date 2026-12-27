(** Contract 3 — Temporal Memory Diff HTTP API ([GET /api/v1/memory/diff]).

    Projects {!World_memory_changes}, {!Keeper_memory_os_current},
    {!Keeper_memory_os_events}, and {!Keeper_memory_writer_health} without
    duplicating store formats or inference logic. *)

val diff_json :
  ?now:float ->
  reads_keeper:(string -> bool) ->
  config:Workspace.config ->
  scope:Memory_diff_projection.diff_scope ->
  range:Memory_diff_projection.diff_range ->
  unit ->
  (Yojson.Safe.t, Httpun.Status.t * Yojson.Safe.t) result
(** Projection for [GET /api/v1/memory/diff]. A database-backed World
    diff reports [observed_rev], the latest ledger revision this reader gets at
    its read snapshot, independent of the requested range. A revision can carry
    a public [replacement] when its recorded edge and both endpoint
    claims are visible at that snapshot. [range.end_total] counts ordinary
    Keeper facts or active public World claims at the end of the requested
    window. It is null without complete history linked to the captured
    snapshot, including changes since that window.

    A World diff holds, and counts, the changes of the facts whose Keepers
    [reads_keeper] accepts ({!World_memory_types.fact_readable}). Its revisions,
    index updates and retrieval heat are those of the same reader, so a write
    to a record that it may not read leaves the answer as it was. A digest
    commit counts the whole store and is in no World diff. A Keeper diff does
    not ask [reads_keeper]: the route judges that Keeper before the read. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
(** Register [/api/v1/memory/diff]. *)
