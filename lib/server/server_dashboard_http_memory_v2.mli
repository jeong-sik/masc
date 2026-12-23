(** Contract 3 — World Memory & Temporal Memory Diff HTTP API
    ([GET /api/v1/memory/world] and [GET /api/v1/memory/diff]).

    Projects {!World_memory_store}, {!Keeper_memory_os_current},
    {!Keeper_memory_os_events}, and {!Keeper_memory_writer_health} without
    duplicating store formats or inference logic. *)

val world_json :
  ?now:float ->
  config:Workspace.config ->
  unit ->
  (Yojson.Safe.t, Httpun.Status.t * Yojson.Safe.t) result
(** Projection for [GET /api/v1/memory/world]. *)

val diff_json :
  ?now:float ->
  config:Workspace.config ->
  scope:Memory_diff_projection.diff_scope ->
  range:Memory_diff_projection.diff_range ->
  unit ->
  (Yojson.Safe.t, Httpun.Status.t * Yojson.Safe.t) result
(** Projection for [GET /api/v1/memory/diff]. A database-backed World
    diff reports [observed_rev], the latest ledger revision at its read
    snapshot, independent of the requested range. A revision can carry
    a public [replacement] when its recorded edge and both endpoint
    claims are visible at that snapshot. [range.end_total] counts ordinary
    Keeper facts or active public World claims at the end of the requested
    window. It is null without complete history linked to the captured
    snapshot, including changes since that window. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
(** Register [/api/v1/memory/world] and [/api/v1/memory/diff]. *)
