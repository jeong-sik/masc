(** A direct Add-on action remains a direct request of the actor who
    scheduled it. A workflow may edit its repeat rule, never its arguments. *)

val export
  :  config:Workspace.config
  -> Schedule_domain.schedule_request list
  -> (Server_workflow_toml.action list, string) result
(** Takes the same caller-filtered ledger as the Keeper rows. *)

val plan
  :  config:Workspace.config
  -> keeper_caller:Keeper_access.caller
  -> Server_workflow_toml.action list
  -> (Server_settings_plan.row list, string) result

val apply
  :  config:Workspace.config
  -> agent:string
  -> keeper_caller:Keeper_access.caller
  -> Server_workflow_toml.action list
  -> Server_settings_apply.chosen list
  -> Server_settings_apply.applied list
