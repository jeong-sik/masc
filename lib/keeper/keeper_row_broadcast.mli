(** Says that one Keeper's roster row may have changed.

    The event is [{"type":"keeper_row_changed","name":<keeper>,"ts_unix":...}].
    It carries the Keeper name only. A reader that shows the row reads
    [GET /api/v1/gate/keepers?detailed=true&name=<keeper>] again; that read
    never uses the list cache, so no cache is dropped before the event. An
    answer with no row means the Keeper has none, and a name the reader has
    not seen is a new row. It goes to the observers, as
    [keeper_waiting_inventory_changed] does.

    {!Keeper_registry_setup} sends it when a committed registry swap adds or
    removes the Keeper's entry, or changes its phase or its failure (reason or
    time). A swap that registers the Keeper or removes it sends
    {!roster_changed} as well. {!Keeper_execution_receipt.append} sends it
    after each receipt append. {!Keeper_turn_pulse} (via {!Keeper_heartbeat_loop_cycle},
    {!Keeper_heartbeat_loop} and {!Keeper_turn}) sends it after each turn
    outcome is recorded (RFC-0511 §2.3 S1a). {!Keeper_runtime} sends it when it
    records why the Keeper was not started and the reason is new.

    {!Keeper_owner} sends it after each metadata write it commits, once the
    Owner's projection is updated. It also sends it after a write that raised,
    and after the write failure that fences the Owner's metadata store, because
    a failed durable write can still have changed the file. A transition that
    persists nothing sends nothing. When the write it sends this for creates
    or removes the meta, the Owner sends {!roster_changed} as well.

    Every caller sends it after its write has committed (the Owner on its own
    fiber, the registry inside its lifecycle key lock), so the send must not
    yield and must not fail the write. An exception from [Sse.broadcast_to], a
    [Cancelled] included, is counted on [keeper_sse_broadcast_failures] and
    logged at WARN. *)

val row_changed_event : string

val changed : keeper_name:string -> unit

val roster_changed_event : string

val roster_changed : unit -> unit
(** [{"type":"keeper_roster_changed","ts_unix":...}]: a value every roster row
    reads changed, so a reader rereads the whole roster with [fresh=true].
    {!Server_runtime_assignment_broadcast} sends it on each runtime catalogue
    publication. {!Keeper_registry_setup} sends it when a Keeper is registered
    or removed, and {!Keeper_types_profile.invalidate_keeper_profile_snapshots}
    after a declaration is written. The stored metas name the Keepers that
    {!Keeper_meta_store.persisted_keeper_names_result} lists, so it is also
    sent when that set changes: by {!Keeper_owner} when a metadata write creates
    or removes the Keeper's meta, and when an unreadable meta is moved aside
    ({!Keeper_runtime}, {!Keeper_store_boot_reconcile}). It goes to the same
    observers as {!changed} and fails the same way. *)
