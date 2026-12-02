(** Measures each workspace's filesystem space and announces a change.

    Free space changes with every write on the host, by this server or any
    other process, and the system sends no notice of it. One fiber per
    workspace therefore takes a {!Keeper_disk_pressure.reading} of its
    [.masc] directory each time the previous measurement goes stale, every
    {!Keeper_disk_pressure.snapshot_ttl_sec} seconds.
    When the reading differs from the previous one, the fiber reports a
    [host_disk] Dashboard observation for that workspace. The Shell read
    model, which carries the reading, is rebuilt on it and announced as
    [runtime_resolved] once published. Readers follow that announcement and
    do not ask on a timer. *)

val install :
  state:Mcp_server.server_state -> sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> unit
(** Start the fiber for the current workspace and for each replacement. A
    replaced workspace's fiber is cancelled with its scope. A fiber that fails,
    including on a malformed [MASC_KEEPER_DISK_SNAPSHOT_TTL_SEC], is logged and
    ends without stopping the server or its other maintenance; an
    out-of-memory or stack overflow is raised again. *)

val watch :
  clock:_ Eio.Time.clock ->
  period:float ->
  read:(unit -> Keeper_disk_pressure.reading) ->
  announce:(unit -> unit) ->
  unit
(** Take a reading, then one every [period] seconds, and call [announce] after
    each reading that differs from the one before. The first reading is the baseline and is not announced: a reader
    that connects reads the current value. Runs until cancelled. *)
