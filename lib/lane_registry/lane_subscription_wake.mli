(** Enqueues coalesced one-shot [masc.keeper_wake] schedules for Add-on Lane
    subscriptions opted into [wake = true] whose rows changed since their Keeper
    last acknowledged them ({!Lane_addon_subscription.unread_wake_candidates}),
    and cancels pending wakes when [wake] is turned off, a subscription is
    removed, or its Keeper loses read authority. The saved choice is read
    again after entering the Keeper intake. A concurrent save and the
    final insertion or cancellation are serialized through publication.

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
    - A retained [Failed] row for [(key, instance_id, latest_sequence)] also
      blocks automatic same-sequence re-enqueue so persistent dispatch
      rejections ([Schedule_rejected], [Unsupported_payload], or
      [Occurrence_rejected] while the target Keeper remains absent or
      unchanged) do not accumulate duplicate generation rows on every workspace
      event. The [Failed] row stays in [Schedule_store] as failure evidence
      until {!Schedule_store.refresh_due} retention removes it. Transient
      dispatch errors already remain [Due] inside [Schedule_runner] without
      entering [Failed]. When [Failed] ended in [Occurrence_rejected] (target
      Keeper metadata absent at dispatch time) and
      {!Keeper_meta_store.read_meta_presence} later observes a [Meta_present]
      snapshot whose finite [created_at] is strictly after the failed wake's
      finite [finished_at], a fresh generation id is enqueued once for the
      recreated Keeper. Non-finite timestamps fail closed (block). Because
      [keeper_meta.created_at] has whole-second RFC 3339 precision while
      [wake.finished_at] can carry sub-second precision, a recreation inside the
      exact same UTC second remains blocked until a newer sequence arrives or
      retention removes the row, avoiding same-second retry loops.
    - When a pending [Scheduled]/[Due] wake is cancelled (or a leftover
      [Cancelled] [lane-sub-wake:] row is encountered during reconciliation),
      if it has no wake-delivery records for its [schedule_id], empty
      [prior_instance_ids], and no schedule notes it is pruned via
      [Schedule_service.prune ~selection] so repeated [wake] off/on toggles do
      not leave un-expirable rows in [schedules.json]
      ({!Schedule_store.refresh_due} only expires rows with a finished wake).
      A [Cancelled] row that retains wake-delivery history or notes is kept
      (the note read precedes {!Schedule_service.prune}'s ledger lock, and
      generation allocation also skips any [schedule_id] that already has
      append-only notes so an orphaned note cannot attach to a reused id),
      does {b not} block the same unread sequence, and allocates the next
      generation id on re-enable so [Schedule_store.insert_request] never
      collides with the retained terminal row.
    - A retained [Expired] row does not block the same unread sequence and
      advances the generation counter if present.
    - If a Keeper directly runs [read] and [acknowledge] before an already
      queued one-shot wake fires, that wake is not withdrawn; its turn simply
      observes no remaining unread observations.

    Reuses [Schedule_service.create], [Schedule_service.cancel] (with
    [Keeper_schedule_cancel_withdrawal.run]), and [Schedule_service.prune] so
    full schedule and reaction-ledger observability is preserved without
    modifying [Keeper_event_queue]. *)

val schedule_id_of_candidate :
  ?generation:int -> Lane_addon_subscription.wake_candidate -> string
(** Deterministic schedule id:
    [lane-sub-wake:<subscription_key>:<instance_id>:<latest_sequence>:<generation>]
    (where [generation] defaults to [0]). *)

val install : unit -> unit
(** After every durable Lane Add-on change and every saved subscription,
    reconcile stale pending subscription wakes (cancelling [Scheduled]/[Due]
    rows whose subscription is absent, has [wake = false], or is no longer
    readable by its Keeper, and pruning never-run note-free [Cancelled]
    [lane-sub-wake:] rows), then inspect unread [wake = true] candidates under
    each Keeper's own read authority and enqueue at most one non-terminal
    one-shot [masc.keeper_wake] schedule per subscription. Errors are logged
    and never raised. *)

module For_testing : sig
  type outcome =
    | Enqueued of string
    | Already_enqueued of string
    | Cancelled_stale of string
    | Skipped_unregistered of string
    | Withdrawn of string
    | Failed of string * string

  val enqueue_due_wakes_detailed :
    ?now:float ->
    ?runner_tick_sec:float ->
    config:Workspace.config ->
    unit ->
    (outcome list, string) result
end
