(** Which Keeper owns an installation, from its running instance or its saved records. *)

val installation_keeper_owner
  :  config:Workspace.config
  -> installation_id:string
  -> (string option, string) result
(** Resolve the [Keeper_only] owner of a declared Lane Add-on [installation_id]
    from live entries, current configuration visibility, active retained
    bindings, and (when no active binding remains) detached retained bindings so
    detaching an instance does not drop the Keeper guard on surviving schedules.
    Returns [Ok None] when the installation is shared, operator-only, or not yet
    attached; returns [Error] when bindings are unreadable or name conflicting
    Keeper owners. *)

val installation_keeper_owner_for_provision :
  config:Workspace.config -> installation_id:string -> (string option, string) result
(** Reconciles current ownership with retained ownership before a personal
    connection grant. A pending declaration cannot conceal another retained owner. *)

val installation_keeper_owner_at_revision : config:Workspace.config ->
  installation_id:string -> run_id:string -> configuration_revision:string ->
  (string option, string) result
(** Current non-detached installation only, at the exact applied declaration
    revision and run. [None] is its shared/operator identity; absence, stale
    revision, unreadable ownership and conflicting instances are errors. *)
