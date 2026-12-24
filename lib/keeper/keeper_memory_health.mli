(** Read-only fleet health over the ordinary and source-bound current snapshots
    recall consumes. *)

type row =
  { health : Keeper_memory_health_snapshot.keeper_health
  ; writer : Keeper_memory_writer_health.keeper_writer
  }

type 'rows reading =
  { generated_at : float  (** The clock the rows' ages and hours are counted from. *)
  ; rows : 'rows
  }

val read_fleet : base_path:string -> row list reading
(** Every Keeper's row, largest stored Memory first.
    A row is read from disk once and kept until its Keeper's inputs change.
    Run it on a pool worker: a cold row parses that Keeper's stores. *)

val read_row : base_path:string -> keeper:string -> row option reading
(** [keeper]'s row alone, equal to the one {!read_fleet} has for it, or
    [None] when the fleet has none (it left, or was never there). The name is
    matched against the Keepers of the fleet, so it never names a file on its
    own. *)

val totals : row list -> Keeper_memory_health_totals.t

val fleet_to_json : row list reading -> Yojson.Safe.t

val row_to_json : row option reading -> Yojson.Safe.t
(** [{"schema", "generated_at", "keeper"}] where ["keeper"] is the element
    {!fleet_to_json} carries for the Keeper under ["keepers"], or [null]. *)

val watch_fleet :
  base_path:string -> config_keepers_dir:string -> runtime_keepers_dir:string ->
  (keepers_dir:string -> keeper_id:string -> bool)
(** Invalidate affected rows before announcement.
    Install with resolved roots. The returned hook performs no path lookup
    and reports whether the changed input feeds the active fleet. *)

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
  val invalidate : base_path:string -> keeper:string -> unit
  (** Empty [keeper]'s cached row under [base_path]. A test that writes an
      input file directly has no writer to announce the commit [install]
      listens for, so it says so here instead.

      The lookup uses the running table's directory when one exists,
      and the configured directory otherwise. *)

  val with_runtime :
    keeper_health:
      (config:Workspace.config
       -> keepers_dir:string
       -> string
       -> Keeper_memory_health_snapshot.keeper_health) ->
    (unit -> 'a) -> 'a
end
