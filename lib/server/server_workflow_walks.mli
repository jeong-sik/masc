(** A Lane exact request can go to a walk only when the runtime model
    table is absent. These checks do not deliver requests or call a model. *)

type rack

val read
  :  config:Workspace.config
  -> patches:(Patchbay_toml.patch_doc list, string) result Lazy.t
  -> rack
(** The declarations and patches are read only when needed for this request. *)

val find_declaration
  :  rack
  -> Runtime_schema.addon_lane
  -> (Lane_addon_config.declaration option, string) result
(** An uninstalled or unselected output is absent. An incomplete scan
    is an error, never an empty list of choices. *)

val declaration
  :  rack
  -> Runtime_schema.addon_lane
  -> (Lane_addon_config.declaration, string) result
(** The selected output of the installed declaration, including its run. *)

val handoff
  :  rack
  -> Runtime_schema.addon_lane
  -> run_id:string
  -> (string * Yojson.Safe.t, string) result
(** A human-readable route and the revisions of the declaration and
    receiving patches the operator compared. *)

val preserve
  :  rack
  -> models:(Server_workflow_model_rules.t list, string) result Lazy.t
  -> Patchbay_patch_store.replacement_check
(** Check before removing the last working route for an unassigned output. *)
