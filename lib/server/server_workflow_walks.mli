(** A Lane exact request can go to a walk only when the runtime model
    table is absent. These checks do not deliver requests or call a model. *)

type rack

val read
  :  config:Workspace.config
  -> patches:(Patchbay_toml.patch_doc list, string) result Lazy.t
  -> rack
(** The declarations and patches are read only when needed for this request. *)

val selected_output
  :  rack
  -> Runtime_schema.addon_lane
  -> ((Lane_addon_config.declaration * Lane_addon_types.exact_route) option, string) result
(** The installation and the route of the exact output it selected.
    An uninstalled or unselected output is absent. An incomplete scan is
    an error, never an empty list of choices. *)

val handoff
  :  rack
  -> Runtime_schema.addon_lane
  -> run_id:string
  -> (string * Yojson.Safe.t, string) result
(** A human-readable route and the revisions of the declaration and
    receiving patches the operator compared. *)

val model_revision
  :  rack
  -> Runtime_schema.addon_lane
  -> assigned:bool
  -> (string option, string) result
(** Bind a direct model edit to the selected output's current declaration.
    A stored assignment may outlive its installation ([Ok None]).
    A selected [Patch_only] output refuses any direct table, including
    edits to an existing or disabled one. *)

val preserve
  :  rack
  -> models:(Server_workflow_model_rules.t list, string) result Lazy.t
  -> Patchbay_patch_store.replacement_check
(** Check before removing the last working route. A model table cannot
    replace a walk when the package requires patch delivery. *)
