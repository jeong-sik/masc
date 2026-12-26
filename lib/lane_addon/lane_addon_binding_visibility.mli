(** Who may read an installation, worked out from what its binding reads. *)

val filter_visible_declarations :
  reader:Lane_addon_visibility.reader ->
  Lane_addon_config.declaration list ->
  Lane_addon_config.declaration list
(** Filter declarative add-on definitions by what [reader] reads, with the
    desired-visibility resolution of
    {!Lane_addon_configuration_pass.reconcile_configuration} and the rule of
    the Lane listings ({!Lane_addon_visibility.reads}). [Operator_configuration] sees every declaration;
    non-operator callers see only declarations whose resolved desired visibility
    admits them (unresolved upstream dependencies or cycles fail closed). *)

val reads_declaration :
  Lane_addon_instance.manager -> access:Lane_addon_sources.access -> string -> bool

val binding_visibility :
  Lane_addon_instance.manager -> access:Lane_addon_sources.access ->
  ?resolve_visibility:(string -> (Lane_addon_visibility.visibility, string) result) ->
  Yojson.Safe.t -> (Lane_addon_visibility.visibility, string) result

val installation_visibility :
  Lane_addon_config.declaration -> Lane_addon_visibility.visibility ->
  (Lane_addon_visibility.visibility, string) result

val declaration_desired_visibility :
  Lane_addon_config.declaration list -> string list -> Lane_addon_config.declaration ->
  (Lane_addon_visibility.visibility, string) result

val declaration_visibilities :
  Lane_addon_config.declaration list -> (string * Lane_addon_visibility.visibility) list

val preserve_state_owner :
  configuration:Lane_addon_retained_binding.configuration_owner option ->
  visibility:Lane_addon_visibility.visibility -> package:Lane_addon_types.package ->
  Yojson.Safe.t list -> (unit, string) result
