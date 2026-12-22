(** Filesystem scanner and canonical-workspace Skill snapshot publisher. *)

type workspace
type workspace_error = Config_dir_resolver.canonical_base_path_error

type config_observation =
  { path : string
  ; source_text : string
  }
(** What was read and from where. [path] is the runtime.toml the snapshot is
    built from; it is stored with the published snapshot and named in its log
    line and health reasons. *)

type published = private
  { snapshot : Skill_catalog_snapshot.t
  ; config_path : string
  }

type publication =
  | Published of Skill_catalog_snapshot.t
  | Unchanged of Skill_catalog_snapshot.t
  | Workspace_retired

type additional_source = {
  source : Skill_source_config.source;
  ownership_root : string;
}
type additional_source_diagnostic = {
  source_id : Skill_source_config.source_id;
  message : string;
}

val workspace_of_base_path : base_path:string -> (workspace, workspace_error) result
(** Create or return the publication authority for a canonical workspace. *)

val find_workspace_of_base_path :
  base_path:string -> (workspace option, workspace_error) result
(** Lookup only. This never creates a publication slot. *)

val refresh :
  workspace:workspace ->
  user_home:string option ->
  read_config:(unit -> config_observation) ->
  publication
(** Serialize the complete config observation, scan, reduction, and publish
    transaction for one workspace. It is one job of the domain pool, when the
    process has a pool. [read_config] runs in that job after the workspace lock
    is acquired: when it reads the file there, an older reading never replaces
    a newer one. A cancelled caller waits for a job that has started. The job
    publishes everything or nothing, and that caller does not learn which.

    Every publication, from here or from [update_additional_sources], is
    logged by one rule: the first one logs the config state it publishes, and
    a later one logs only a change of config state, judged against the
    snapshot it replaced. *)

val refresh_reading :
  workspace:workspace ->
  user_home:string option ->
  read_config:(unit -> (config_observation, 'error) result) ->
  (publication, 'error) result
(** {!refresh} with a reading that can fail. Nothing is published then. *)

val install_publication_observer : (unit -> unit) -> unit
(** Install the process-wide observer called after every [Published]
    publication, whichever call made it. An [Unchanged] one does not call it.
    The server installs the full-health invalidation and the
    [skill_catalog_published] announcement here
    ([Server_skill_catalog_broadcast]), so [/health?full=1] reads the new
    catalog without waiting for its periodic refresh and observers read the
    skills again. It runs on the domain that published, a pool worker in the
    server. An observer failure is logged and never changes the publication. *)

val additional_source_diagnostics :
  workspace:workspace -> additional_source_diagnostic list
val has_additional_sources : workspace:workspace -> bool
val update_additional_sources :
  workspace:workspace -> sources:additional_source list -> (publication, string) result
(** Recompose against the last published configuration observation. This does
    not reread or modify runtime.toml, so an optional package cannot change the
    workspace's selected Skill configuration. Before initial publication it
    records the source request and returns an availability diagnostic. *)

val current : workspace:workspace -> Skill_catalog_snapshot.t option
val current_published : workspace:workspace -> published option
(** The current snapshot with the runtime.toml path it was built from. *)
val retire : workspace:workspace -> unit
(** Remove an inactive workspace slot. The slot is removed only if it is still
    the registered instance for the canonical workspace identity. *)

val workspace_base_path : workspace -> string
