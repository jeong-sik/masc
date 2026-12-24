(** Announces {!Keeper_event_queue_changed_event} for the Keeper whose event
    queue or reaction record was written (RFC-0480 §3.4). *)

val install : sw:Eio.Switch.t -> unit
(** Installs the event-queue and reaction-ledger change observers and the
    fiber that announces for them. The observer runs on the writer, for the
    event queue under the Keeper's queue owner lock: it only wakes the fiber,
    which sends one {!Keeper_event_queue_changed_event} per changed Keeper.
    Direct [Schedule_due] ledger writes and durable scheduled queue
    dispositions also record a workspace-scoped [Scheduled_automation]
    observation. A failed raw broadcast is counted on [SseBroadcastFailures]
    and logged. *)
