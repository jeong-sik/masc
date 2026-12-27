(** Measures the space of the workspace's filesystem and announces a change.

    Free space changes with every write on the host, by this server or any
    other process, and the system sends no notice of it. One fiber therefore
    takes a {!Keeper_disk_pressure.reading} of the workspace's [.masc]
    directory each time the previous measurement goes stale, every
    {!Keeper_disk_pressure.snapshot_ttl_sec} seconds.
    When the reading differs from the previous one, the fiber reports a
    [host_disk] Dashboard observation for that workspace. Readers follow that
    announcement and do not ask on a timer. The top bar reads
    [Query.hostDisk], and the Infra card and the TUI read the sandbox fleet.
    Both measure the directory again for each read
    ({!Keeper_disk_pressure.measure}). *)

val install :
  config:Workspace.config -> sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> unit
(** Start the fiber. When it fails, the failure is logged and the fiber ends
    without stopping the server or its other maintenance, as every maintenance
    fiber does. *)

val watch :
  clock:_ Eio.Time.clock ->
  period:float ->
  read:(unit -> Keeper_disk_pressure.reading) ->
  announce:(unit -> unit) ->
  unit
(** Take a reading, then one every [period] seconds, and call [announce] after
    each reading that differs from the one before. The first reading is the baseline and is not announced: a reader
    that connects reads the current value. Runs until cancelled. *)
