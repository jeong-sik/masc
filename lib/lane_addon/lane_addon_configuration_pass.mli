(** One pass over the declaration files: attaches, replaces, detaches and cleans up until the running instances match them, and the service that repeats it. *)

(** Reconcile a complete TOML declaration inventory with owned observers.
    {!Lane_addon_snapshot.configuration_json} reads what the pass found: the
    issues, and each declaration with its exact [source_revision], a typed
    [application] observation and the optional current [ui_category].
    Category-only manifest edits preserve worker identity and authority. Each
    worker's package and retained history preserve its original category;
    current-installation grouping reads the matching current declaration,
    never an older worker when the declaration is unavailable.
    Operator Inspect recomputes this observation
    from live and retained owners without triggering reconciliation or cleanup.
    Non-operator callers receive an Unknown application observation; new worker
    identity/error details are operator-only.
    Malformed declarations and incomplete reads preserve the last applied
    configuration. Confirmed declaration removal detaches its owned observer.
    Orphan sweep issues are reported for the installation directory. They do
    not determine a worker's application state. Disabled declarations can
    still lead to orphans but do not on their own require a reachable engine.
    The directory is explicit for isolated feature tests. *)
val reconcile_configuration : config:Workspace.config -> directory:string ->
  (unit, string) result

(** Declaration reads and writes use the same explicit authority boundary as
    [dispatch]; an omitted [access] grants no private authority. *)
(** HTTP and Keeper editors share the configuration serializer with reconcile
    and managed Detach. Saving bytes only nudges the existing maintenance owner;
    its receipt never claims that a worker has already applied the change. *)
(** Start independent server-owned configuration maintenance using the existing
    maintenance cadence. Runs once at startup and after owned cleanup completes. *)

val start_configuration_service : config:Workspace.config -> sw:Eio.Switch.t ->
  clock:_ Eio.Time.clock -> unit

val expect_configuration_service : config:Workspace.config -> unit
(** Say that this server will start configuration maintenance. A server start
    brings its Keepers up first, and {!still_starting} tells them from here on
    that their tools are coming. *)

val still_starting : config:Workspace.config -> access:Lane_addon_sources.access -> bool
(** Whether tools that [access] reads are still coming after a server start:
    configuration maintenance is expected or has not ended its first pass, an
    enabled declaration waits for the cleanup of its previous worker, or a worker has
    not finished starting. Only MCP tool packages that export a tool count. A
    worker that failed, stops or detaches does not, nor does a declaration the
    last pass left an issue for. A cleanup or a start that never ends keeps this
    true, and so do records of earlier instances that cannot be read, so the
    caller bounds its wait. A pass that met a declaration file while it was being
    saved attaches nothing and answers false until the next pass. *)

val wake_expired_exact_waits : Lane_addon_instance.manager -> now:float -> unit
(** What each maintenance beat does first: every live worker with an exact
    request whose {!Lane_addon_instance.exact_retry_at} is not after [now] runs a
    host request cycle. Only this ends the rests that last until a beat
    ({!Lane_addon_exact_rings.release_for_beat}). *)

val routes_changed : config:Workspace.config -> unit
(** A patch was saved or deleted, after it was written. Every live worker with an
    open exact request that rang patch walks runs a host request cycle, and a ring
    or a rest from before the change is sent again
    ({!Lane_addon_exact_rings.run}). Which patch changed is not asked: a resting
    request of any worker rings once more. *)

val walk_settled : config:Workspace.config -> Lane_addon_exact.patch_walk_ref -> unit
(** This walk ended for one of its events, after its receipt said how. Every live
    worker with an open request that rang the walk
    ({!Lane_addon_exact_rings.awaits}) runs a host request cycle, which reads the
    end from the receipt. Which event ended is not asked: a request whose own walk
    still runs reads that and waits on. *)

val nudge_configuration : config:Workspace.config -> unit
(** Request an immediate configuration reconciliation pass on the workspace's
    existing maintenance owner, e.g. after a Keeper owner provisions a webhook
    credential. Safe no-op if configuration maintenance is not running. *)
val await_declared_tool : config:Workspace.config -> name:string -> unit
(** Returns once {!Lane_addon_exports.tool_export_snapshot} can answer for the exported tool
    [name]: this process has read the declarations, and no enabled installation
    whose package exports the tool is starting, being replaced, or waiting for
    the cleanup of an earlier worker. An installation that failed is not waited
    for, nor is one whose earlier worker could not be cleaned up. The caller's
    cancellation reaches the wait. *)

(** One native instance this server detached while stopping. [settlement] is
    [Ok ()] once its cleanup settled Detached, or the reason it did not. *)
module Shutdown_detach : sig
  type t = {
    instance_id : string;
    package_id : string;
    settlement : (unit, string) result;
    elapsed_s : float;
  }
end

(** Graceful stop. Stop
    this workspace's configuration maintenance, Detach every live native
    instance that is not Detached and wait for each cleanup to settle. The
    configuration mutex is held for the whole wait. A settled instance leaves
    a Detached record, so the next server's reconciliation attaches its
    declaration instead of retiring the record. The new attach still reopens
    the installation claim slot when one remains, and that slot's cleanup
    descriptor is read then. Container instances are left to the next server's
    label sweep. The caller bounds the wait; an instance it cuts short stays
    Detaching or attached and the next server recovers it from its binding.
    [Error] means the server background owner is unavailable and nothing was
    detached. *)
val detach_native_for_shutdown : config:Workspace.config ->
  (Shutdown_detach.t list, string) result

type configuration_service = Expected | Running of { stop : unit -> unit }
val configuration_services : (string, configuration_service) Hashtbl.t
