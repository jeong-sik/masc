(** Admin operations on one workflow. Settings retain their own storage
    and locks. A schedule edit runs last against the patches actually saved. *)

type exported =
  { toml : string
  ; lock_warnings : string list
  ; omitted : int
  }

val export
  :  config:Workspace.config
  -> keeper_caller:Keeper_access.caller
  -> Settings_item.t list
  -> (exported, string) result

val preview
  :  config:Workspace.config
  -> keeper_caller:Keeper_access.caller
  -> Server_workflow_toml.t
  -> (Server_settings_plan.row list, string) result

val apply
  :  config:Workspace.config
  -> agent:string
  -> keeper_caller:Keeper_access.caller
  -> Server_workflow_toml.t
  -> Server_settings_apply.chosen list
  -> Server_settings_apply.applied list
