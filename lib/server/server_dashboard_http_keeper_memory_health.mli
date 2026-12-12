(** Read-only fleet health over the ordinary and source-bound current snapshots
    recall consumes. *)

type keeper_health

val keeper_memory_health_http_json : base_path:string -> Yojson.Safe.t

val fleet_request : base_path:string -> string * (unit -> Yojson.Safe.t)
(** Cache key and deferred computation from one sample of the served table. *)

val watch_fleet :
  base_path:string -> config_keepers_dir:string -> runtime_keepers_dir:string ->
  (keepers_dir:string -> keeper_id:string -> bool)
(** Invalidate affected rows and fleet payloads before announcement.
    Install with resolved roots. The returned hook performs no path lookup
    and reports whether the changed input feeds the active fleet. *)

val fleet_cache_key : base_path:string -> string
(** The key the route caches {!keeper_memory_health_http_json} under. A
    write to one of its inputs empties it before the write is announced, so a
    fleet read after the announcement does not answer older than the row read
    it announced. *)

val keeper_memory_health_row_http_json : base_path:string -> keeper:string -> Yojson.Safe.t
(** [keeper]'s row alone, as [{"schema", "generated_at", "keeper"}] where
    ["keeper"] is the element {!keeper_memory_health_http_json} carries for
    it under ["keepers"], or [null] when the fleet answer has no row for
    [keeper] (it left, or never had one). The name is matched against the
    Keepers that answer lists, so it never names a file on its own. *)

val invalidate_after_write : keepers_dir:string -> keeper_id:string -> unit
(** Empty [keeper_id]'s cached row when [keepers_dir] is a root a read of
    that row registered: the config root the row is cached under, or the
    runtime root next to it. The next read recomputes that Keeper alone, not
    the fleet. [keepers_dir] is resolved through symlinks, as
    {!Keeper_memory_health_input} and {!Keeper_memory_commit_notifications}
    name it; this looks nothing up on the filesystem, so it can run inside
    either signal's callback. A root no read registered, or a Keeper with no
    cached row, is left alone. *)

val install : ?sw:Eio.Switch.t -> unit -> unit
(** Subscribe to {!Keeper_memory_commit_notifications} to invalidate only the
    changed Keeper after an authoritative Ordinary or Source_bound snapshot
    commit. Idempotent: calling [install] again unsubscribes the prior
    registration under a mutex. When [~sw] is provided, registers an
    [Eio.Switch.on_release] cleanup hook. *)

module For_testing : sig
  val keeper_health : config:Workspace.config -> keepers_dir:string -> string -> keeper_health

  val invalidate : base_path:string -> keeper:string -> unit
  (** Empty [keeper]'s cached row under [base_path]. A test that writes an
      input file directly has no writer to announce the commit [install]
      listens for, so it says so here instead.

      The lookup uses the running table's directory when one exists,
      and the configured directory otherwise. *)

  val with_runtime :
    keeper_health:(config:Workspace.config -> keepers_dir:string -> string -> keeper_health) ->
    (unit -> 'a) -> 'a
end

(** Complete current snapshots grouped by canonical keeper identity for a
    workspace memory curator. Read-only: source file bindings are reported as
    stored, never presented as revalidated. Missing and unreadable stores are
    distinct. There is no atomic cross-keeper snapshot or synthesized revision. *)
val workspace_memory_context_http_json : base_path:string -> Yojson.Safe.t
