(** Choose creation or reconfiguration only if the manifest that supplied
    the defaults still matches the one observed with the metadata. *)

type 'meta decision =
  | Already_exists
  | Conflict of Keeper_turn_up_config_persistence.conflict
  | Create of Keeper_turn_up_config_persistence.config_revision
  | Update of Keeper_turn_up_config_persistence.config_revision * 'meta

val decide :
  create_only:bool ->
  snapshot:Keeper_types_profile.declarative_manifest_snapshot ->
  observed:Keeper_turn_up_config_persistence.config_revision ->
  'meta option ->
  'meta decision
(** [create_only] refuses an existing manifest or metadata. Both success
    paths carry the observed Runtime assignment and the parsed manifest
    revision into the locked compare-and-set at commit. *)
