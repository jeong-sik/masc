(** The heartbeat's chores clock (RFC
    a-keeper-takes-every-waiting-message-in-one-turn 4.1-3).

    A Keeper lane's heartbeat runs on two fibers. The event line requester
    asks the Owner for one autonomous turn and waits until that turn ends. The
    chores clock publishes presence and its metric, writes the heartbeat
    snapshot and reconciles Gate continuations on its own interval, so a turn
    the requester waits for does not stop them. The clock never touches the
    event line request, the turn slot, [wakeup], [at_tick] or the cadence
    handshake; those belong to the requester. *)

val tick :
  ctx:'a Keeper_types_profile.context ->
  registry_entry:Keeper_registry.registry_entry ->
  meta:(unit -> Keeper_meta_contract.keeper_meta) ->
  consecutive_failures:int ref ->
  last_snapshot_ts:float ref ->
  stage_timing:Keeper_keepalive_signal.stage_timing ->
  unit
(** One round of chores: presence and its failure reason, the snapshot when
    its interval has passed, then Gate reconciliation when lifecycle
    admission lets the Keeper work. It records the presence and snapshot
    stages.

    [consecutive_failures] is the lane's presence failure count. Presence
    raises and clears it here, and the requester's work-health refresh also
    clears it; both fibers run on the lane's domain, so neither reads it
    halfway through the other's write. *)

val alongside :
  clock:_ Eio.Time.clock ->
  interval_sec:(unit -> float) ->
  stop:bool Atomic.t ->
  chores:(unit -> unit) ->
  (unit -> 'a) ->
  'a
(** [alongside ~clock ~interval_sec ~stop ~chores requester] runs [requester]
    on the calling fiber and [chores] on a fiber of its own, once at once and
    then every [interval_sec ()] seconds. The interval is read before each
    sleep. Once [stop] is set the clock starts no new round.

    Both fibers share the lane's lifetime. The call returns [requester]'s
    value when it returns, and the clock is cancelled then. An exception from
    either fiber cancels the other and is raised from this call, so a
    [Keeper_registry.Keeper_fiber_crash] from the requester or an exception
    the chores do not recover from ends the lane. *)
