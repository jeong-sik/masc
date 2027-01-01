(** Admin operations on one workflow. Settings retain their own storage
    and locks. Queue returns go first. Handoffs to Patchbay read the
    patches actually saved. The Runtime item here is scoped to the named
    Add-on outputs and cannot replace the full file. *)

type exported =
  { toml : string
  ; lock_warnings : string list
  ; omitted : int
  ; choices : Server_workflow_schedules.choice list
  }

val export
  :  config:Workspace.config
  -> keeper_caller:Keeper_access.caller
  -> Settings_item.t list
  -> (exported, string) result

val draft
  :  config:Workspace.config
  -> keeper_caller:Keeper_access.caller
  -> patch_id:string
  -> wake:Patchbay_first_class.wake_mode
  -> (string * string) list
  -> (string, string) result
(** Pairs of schedule id and Keeper from the read. Generate ordinary,
    editable TOML for a new patch and those queue wakes. No writes. *)

val output_options
  :  config:Workspace.config
  -> (Server_workflow_outputs.choice list * string list, string) result
(** Installed outputs assigned to models and configured Operator Keeper
    names eligible to host a walk. No provider settings or instructions. *)

val draft_output
  :  config:Workspace.config
  -> patch_id:string
  -> keeper:string
  -> instructions:string
  -> Server_workflow_outputs.choice
  -> (string, string) result
(** Recheck the chosen assignment and host. Draft a patch with a single
    tool-free walk and the corresponding explicit output handoff. No writes. *)

val preview
  :  config:Workspace.config
  -> keeper_caller:Keeper_access.caller
  -> Server_workflow_toml.t
  -> (Server_settings_plan.row list, string) result

val in_save_order
  :  Server_workflow_toml.t
  -> Server_settings_plan.row list
  -> (string * Server_settings_plan.row) list
(** Each preview row with its save group, in the same order as a full
    selection. The server determines the order again on apply. *)

val apply
  :  config:Workspace.config
  -> agent:string
  -> keeper_caller:Keeper_access.caller
  -> Server_workflow_toml.t
  -> Server_settings_apply.chosen list
  -> Server_settings_apply.applied list
