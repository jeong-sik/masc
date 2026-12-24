(** What a declaration file marked by the operator may do that another file may not, and who may change it. *)

val operator_owned : configuration:'a option -> source_access:Lane_addon_sources.access -> bool

val host_process_denied : string

val authorize_execution :
  access:Lane_addon_sources.access -> Lane_addon_types.package -> (unit, string) result

val same_access : Lane_addon_sources.access -> Lane_addon_sources.access -> bool

val operator_authority_is_operator_only : string

val marker_lifts_it : string

type declared_authority = { executes_as : Lane_addon_sources.access; reads_as : Lane_addon_sources.access }

val declared_authority :
  Lane_addon_config.authority -> Lane_addon_visibility.visibility ->
  (declared_authority, string) result

val admit_declared :
  workspace:string -> configuration:'a option -> Lane_addon_config.declaration ->
  Lane_addon_visibility.visibility -> declared_authority -> (unit, string) result

val operator_held : Lane_addon_instance.entry -> bool

val change_declaration_file :
  access:Lane_addon_sources.access -> Lane_addon_config.authority -> (unit, string) result
