(** The Add-on output tables of runtime.toml. They share one revision and
    a single save through the model editor. Other runtime settings are
    neither exported nor accepted as workflow settings. *)

val export
  :  config:Workspace.config
  -> (Server_workflow_model_rules.t list * int, string) result

type choice =
  { lane : Runtime_schema.addon_lane
  ; run_id : string
  ; enabled : bool
  ; patch_only : bool
  }

type choices = { available : choice list; unreadable : int }

val choices : config:Workspace.config -> (choices, string) result
(** Current model assignments on enabled shared installations. A model
    explicitly turned off stays distinguishable from an active one. A
    [patch_only] output with a table is blocked even when it is off. If the
    owner of an installation cannot be established, only the number of
    affected outputs is returned. *)

val plan
  :  config:Workspace.config
  -> Server_workflow_toml.t
  -> (Server_settings_plan.row list * Patchbay_patch_store.replacement_check, string) result
(** Check the proposed rack when handing off. A patch removing the last
    receiver must have a replacement already stored. *)

val before_replace_patch : config:Workspace.config -> Patchbay_patch_store.replacement_check

val apply
  :  config:Workspace.config
  -> agent:string
  -> Server_workflow_model_rules.t list
  -> Server_settings_apply.chosen list
  -> Server_settings_apply.applied list
(** For a handoff, compare the route on disk under the patch lock before
    committing the explicit removal of the output's model table. *)
