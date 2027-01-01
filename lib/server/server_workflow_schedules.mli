(** Schedule routing in an operator workflow. The delivery field is read
    from and written to the schedule store. The patch owns the wake mode. *)

type choice =
  { schedule : Server_workflow_toml.schedule
  ; has_reply : bool
  ; recurrence : Schedule_domain.recurrence
  }

val export
  :  config:Workspace.config
  -> keeper_caller:Keeper_access.caller
  -> (choice list * Server_workflow_toml.action list, string) result
(** Only recurring wakes and direct actions readable by this caller, excluding
    a person’s Keeper. Both lists are projections of the same read. *)

val check_draft
  :  config:Workspace.config
  -> keeper_caller:Keeper_access.caller
  -> Server_workflow_toml.schedule list
  -> Patchbay_toml.patch_doc
  -> (unit, string) result
(** A new patch must wire a current queue wake and must not double up an
    active cable. Use the same delivery checks as preview. *)

val plan
  :  config:Workspace.config
  -> keeper_caller:Keeper_access.caller
  -> Server_workflow_toml.t
  -> (Server_settings_plan.row list * Patchbay_patch_store.replacement_check, string) result
(** Project the file's patches over the ones here. An edit to a schedule
    is compared against its registration and the route it would take.
    Reject a patch that strands a wake left on Patchbay. *)

val before_replace_patch
  :  config:Workspace.config
  -> keeper_caller:Keeper_access.caller
  -> Patchbay_patch_store.replacement_check
(** Under the patch lock, check the current route of each wake whose cable
    this replacement removes. Returning to the queue may have failed or
    have been left out of the selection. *)

val apply
  :  config:Workspace.config
  -> agent:string
  -> keeper_caller:Keeper_access.caller
  -> Server_workflow_toml.schedule list
  -> Server_settings_apply.chosen list
  -> Server_settings_apply.applied list
(** Queue edits run before patch saves, Patchbay edits after them.
    Take the patch lock through a new handoff. Only already stored cables
    count there. A timing edit on an existing route preserves its payload
    without imposing the first handoff's requirements on its current cables.
    The schedule store checks the instance under its own lock. Unless the
    rule changed, timing stays as it stands in that store. *)
