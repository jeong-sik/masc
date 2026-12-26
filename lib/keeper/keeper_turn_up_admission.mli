(** Choose creation or reconfiguration only if the manifest that supplied
    the defaults still matches the one observed with the metadata. *)

type intent =
  | Upsert
  | Create_only
  | Start_declaration of string
      (** Start only the declaration with this committed SHA-256. *)

type 'meta decision =
  | Already_exists
  | Conflict of Keeper_turn_up_config_persistence.conflict
  | Create of Keeper_turn_up_config_persistence.config_revision
  | Update of Keeper_turn_up_config_persistence.config_revision * 'meta

val decide :
  intent:intent ->
  snapshot:Keeper_types_profile.declarative_manifest_snapshot ->
  observed:Keeper_turn_up_config_persistence.config_revision ->
  'meta option ->
  'meta decision
(** [Create_only] refuses an existing manifest or metadata. [Start_declaration]
    requires the same manifest at save, parse and admission, and no metadata.
    Both writes carry the observed Runtime assignment and the parsed manifest
    revision into the locked compare-and-set at commit. *)
