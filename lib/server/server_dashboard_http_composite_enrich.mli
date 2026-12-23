val dashboard_keeper_composite_json :
  config:Workspace.config ->
  Keeper_registry.registry_entry ->
  Yojson.Safe.t


(** Finish receipt and configuration reads before sampling the current
    registered Keeper. No action is returned for a withdrawn registration. *)
val registered_keeper_composite_json :
  config:Workspace.config -> string -> Yojson.Safe.t option
