(** Who may read an installation, and the checks that a caller is one of them. *)

type visibility = Shared | Operator_only | Keeper_only of string

val visibility_to_json : visibility -> Yojson.Safe.t

val visibility_of_fields : (string * Yojson.Safe.t) list -> (visibility, string) result

val can_read : Lane_addon_sources.access -> visibility -> bool

val require_read : Lane_addon_sources.access -> visibility -> (unit, string) result

val resolve_effective_keeper_caller :
  access:Lane_addon_sources.access -> Keeper_access.caller option -> Keeper_access.caller

val require_visibility_for_caller :
  access:Lane_addon_sources.access -> keeper_caller:Keeper_access.caller ->
  scope:Keeper_access_scope.t -> visibility -> (unit, Lane_addon_operation.error) result

val visibility_covers : visibility -> visibility -> bool

val storage_input_allowed : shared_storage:bool -> visibility -> bool

val storage_input_error : string
