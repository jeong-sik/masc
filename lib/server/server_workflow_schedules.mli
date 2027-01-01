(** Schedule routing in an operator workflow. The delivery field is read
    from and written to the schedule store. The patch owns the wake mode. *)

val export
  :  config:Workspace.config
  -> keeper_caller:Keeper_access.caller
  -> (Server_workflow_toml.schedule list, string) result
(** Only the existing recurring wakes that the caller can read and that
    do not belong to a person's Keeper. *)

val plan
  :  config:Workspace.config
  -> keeper_caller:Keeper_access.caller
  -> Server_workflow_toml.t
  -> (Server_settings_plan.row list, string) result
(** Project the file's patches over the ones here. An edit to a schedule
    is compared against its registration and the route it would take. *)

val apply
  :  config:Workspace.config
  -> agent:string
  -> keeper_caller:Keeper_access.caller
  -> Server_workflow_toml.schedule list
  -> Server_settings_apply.chosen list
  -> Server_settings_apply.applied list
(** Called after document saves. Only already stored cables count. Take
    the patch lock through the change to a Patchbay wake. The schedule
    store compares the instance under its own lock and keeps its timing. *)
