val enrich_composite_snapshot_json :
  config:Workspace.config ->
  Keeper_registry.registry_entry ->
  Yojson.Safe.t ->
  Yojson.Safe.t

val dashboard_keeper_composite_json :
  config:Workspace.config ->
  Keeper_registry.registry_entry ->
  Yojson.Safe.t

val dashboard_fleet_composite_json :
  config:Workspace.config -> reads_keeper:(string -> bool) -> unit -> Yojson.Safe.t
(** Every registered Keeper's composite row. A row keeps [secret_projection]
    only when [reads_keeper] admits the row's Keeper (RFC
    keeper-events-reach-their-readers D6). The envelope is cached for every
    reader; the rows are trimmed per call. *)
