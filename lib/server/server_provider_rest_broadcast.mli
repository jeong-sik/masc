(** Tells roster readers which Keepers' shown provider rest moved.

    A roster row shows [runtime_path_rest]: whether the Keeper has a runtime
    to walk, whether that walk is serving or resting, on which runtime, and
    when a resting walk releases.
    It moves when one of the rest-record writers runs
    ({!Runtime_candidate_backpressure.install_rest_observer}) and when a dated rest ends, with no write.

    [install ~sw ~clock ~config] installs the rest-record observer, the
    runtime.toml commit observer
    ({!Runtime_config_commit.install_config_commit_observer}) and, for the
    lane that checks finished work, the lane observer
    ({!Runtime_exact_output_registry.subscribe_lane_changes}),
    which only wake a fiber forked on [sw]. It returns after the fiber captures
    the baseline, so the first later record is compared against that baseline.
    On each wake the fiber recomputes every
    listed Keeper's shown rest, as the row draws it, and sends
    {!Keeper_row_broadcast.changed} for each Keeper whose value moved. It also
    reads {!Server_runtime_alerts.current}, announces
    {!Workspace_dataset_event.Runtime_alerts} when the list differs from the
    last read, and passes each {!Server_runtime_alerts.change} to
    [tell_operator] in order, from a fiber of its own on [sw]. The first list
    read since the start is told as one [Open_at_start] when it holds any
    alert; a list that cannot be read keeps the last one and tells nothing.
    Between
    wakes it waits for the next record, or until the earliest dated release on
    any Keeper's walk, whichever comes first; it keeps no timer per Keeper.
    What a wake reads and compares is one job on the worker pool; the fiber
    makes the announcements. A
    failed recomputation is logged and the previous values are kept, so the
    fiber never fails its switch. *)

val install :
  sw:Eio.Switch.t ->
  clock:_ Eio.Time.clock ->
  config:Workspace.config ->
  tell_operator:(Server_runtime_alerts.change -> unit) ->
  unit
