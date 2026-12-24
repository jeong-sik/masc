(** Server orchestration boundary for workspace Skill snapshot publication. *)

type error = Invalid_workspace of Config_dir_resolver.canonical_base_path_error

type lookup =
  | Not_registered
  | Uninitialized
  | Ready of
      { snapshot : Skill_catalog_snapshot.t
      ; config_path : string
            (** The runtime.toml [snapshot] was built from. *)
      }

type commit_application =
  | Applied of
      { input_source_revision : Runtime_config_projection.config_source_revision
      ; publication : Skill_catalog_snapshot_service.publication
      }
  | Superseded of
      { commit_order : Runtime_config_projection.config_commit_order
      ; applied_order : Runtime_config_projection.config_commit_order
      }

val refresh_from_observation :
  base_path:string ->
  Runtime_config_projection.config_observation ->
  (Skill_catalog_snapshot_service.publication, error) result
(** Publish the Skill snapshot for runtime.toml as [observation] read it, with
    [observation]'s path. Boot comes here with the reading the runtime started
    from; the publication logs itself
    ({!Skill_catalog_snapshot_service.refresh}). *)

val refresh :
  base_path:string -> (Skill_catalog_snapshot_service.publication, string) result
(** Publish the Skill snapshot for runtime.toml as it is on disk. The file is
    read once this refresh has the workspace to itself, so of two refreshes the
    later one never publishes the older file. The Skill refresh route, the
    Skill editor and Keeper Skill publication come here. *)

val apply_commit :
  base_path:string ->
  Runtime_config_projection.config_commit_receipt ->
  (commit_application, error) result

val lookup : base_path:string -> (lookup, error) result
val publish_lane_skills :
  config:Workspace.config -> Lane_addon_exports.skill_export list -> (unit, string) result
(** Compose explicit package Skill sources with the normal workspace source
    catalog. Missing package sources and absent read policy are local export
    diagnostics; runtime.toml and Keeper prompts are not modified. *)

val error_to_string : error -> string

val boot_notice : runtime_config_path:string -> source_text:string -> string option
(** The boot WARN for [[skills]] keys that are accepted but ignored
    (task-1779 B), or [None]. A rejected config is logged by the publication
    itself. *)
