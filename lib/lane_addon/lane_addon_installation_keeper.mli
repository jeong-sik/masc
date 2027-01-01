(** Who may read an installation and which Keeper owns it, from its running
    instance or its saved records. *)

val installation_visibility
  :  config:Workspace.config
  -> installation_id:string
  -> (Lane_addon_visibility.visibility option, string) result
(** Resolve who may read a declared Lane Add-on [installation_id] from live
    entries, current configuration visibility, active retained bindings, and
    (when no active binding remains) detached retained bindings so detaching an
    instance does not drop the guard on surviving schedules. Records that
    differ answer the narrowest: a Keeper's, then the operator's, then
    everyone's. Returns [Ok None] when nothing names the installation yet;
    returns [Error] when bindings are unreadable or name conflicting Keeper
    owners. *)

val installation_keeper_owner
  :  config:Workspace.config
  -> installation_id:string
  -> (string option, string) result
(** The Keeper of a [Keeper_only] {!installation_visibility}. [Ok None] when
    the installation is shared, operator-only, or not yet attached. *)

val installation_visibility_now
  :  config:Workspace.config
  -> installation_id:string
  -> (Lane_addon_visibility.visibility option, string) result
(** {!installation_visibility} for a read. A configuration pass holds its lock
    while a container engine answers, and a list of rows does not wait for that.
    A read during a pass answers from what stands at that moment: an installation
    whose worker the pass has stopped and not yet started again has the visibility its
    declaration gives, as an installation that is turned off has. What changes an
    installation or its schedules asks {!installation_visibility}. *)

val installation_keeper_owner_now
  :  config:Workspace.config
  -> installation_id:string
  -> (string option, string) result
(** The Keeper from {!installation_visibility_now}. Used when rechecking
    an existing receipt inside a worker call. Never wait for a configuration
    pass that may be waiting for that worker to finish. *)

val installation_keeper_owner_for_provision :
  config:Workspace.config -> installation_id:string -> (string option, string) result
(** Reconciles current ownership with retained ownership before a personal
    connection grant. A pending declaration cannot conceal another retained owner. *)

val installation_keeper_owner_at_revision : config:Workspace.config ->
  installation_id:string -> run_id:string -> configuration_revision:string ->
  (string option, string) result
(** Current non-detached installation only, at the exact applied declaration
    revision and run. While its worker finishes calls in a package refresh, the
    revision is that of the declaration it makes way for. [None] is its shared/operator
    identity; absence, stale revision, unreadable ownership and conflicting
    instances are errors. *)
