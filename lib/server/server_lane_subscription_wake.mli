(** Enqueues coalesced one-shot [masc.keeper_wake] schedules for Add-on Lane
    subscriptions opted into [wake = true] when unread observations exist, and
    cancels pending wakes when [wake] is turned off, a subscription is removed,
    or its Keeper loses read authority.

    At most one non-terminal ([Scheduled], [Due], or [Running]) wake exists per
    subscription key at a time: rapid observation bursts (e.g. sequences
    [1 -> 2 -> 3] before the Keeper consumes them) coalesce behind the existing
    unsettled wake instead of queuing one wake per sequence.

    Each schedule id carries both [latest_sequence] and a generation counter
    ([lane-sub-wake:<subscription_key>:<instance_id>:<latest_sequence>:<gen>]):
    - A retained [Succeeded] row for [(key, instance_id, latest_sequence)]
      prevents re-enqueuing a duplicate wake for that same unread sequence
      (until a newer sequence arrives, or the terminal row is pruned from
      [Schedule_store] while the cursor remains unacknowledged).
    - A retained [Cancelled], [Failed], or [Expired] row does {b not} block the
      same unread sequence: toggling [wake] off and back on without a new
      observation (or retrying after a failed wake) allocates the next
      generation id so [Schedule_store.insert_request] never collides with the
      terminal row.
    - If a Keeper directly runs [read] and [acknowledge] before an already
      queued one-shot wake fires, that wake is not withdrawn; its turn simply
      observes no remaining unread observations.

    Reuses [Schedule_service.create] and [Schedule_service.cancel] (with
    [Keeper_schedule_cancel_withdrawal.run]) so full schedule and
    reaction-ledger observability is preserved without modifying
    [Keeper_event_queue]. *)

val schedule_id_of_candidate :
  ?generation:int -> Lane_addon_subscription.wake_candidate -> string
(** Deterministic schedule id:
    [lane-sub-wake:<subscription_key>:<instance_id>:<latest_sequence>:<generation>]
    (where [generation] defaults to [0]). *)

val enqueue_due_wakes : config:Workspace.config -> int
(** Reconcile stale pending subscription wakes (cancelling [Scheduled]/[Due]
    rows whose subscription is absent, has [wake = false], or is no longer
    readable by its Keeper), then inspect unread [wake = true] candidates under
    each Keeper's own read authority and enqueue at most one non-terminal
    one-shot [masc.keeper_wake] schedule per subscription. Returns the number of
    newly created schedules. Errors are logged and never raised. *)

module For_testing : sig
  type outcome =
    | Enqueued of string
    | Already_enqueued of string
    | Cancelled_stale of string
    | Skipped_unregistered of string
    | Failed of string * string

  val enqueue_due_wakes_detailed :
    ?now:float ->
    ?runner_tick_sec:float ->
    config:Workspace.config ->
    unit ->
    (outcome list, string) result
end
