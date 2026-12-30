(** Provider admission waits as MASC events.

    [Llm_provider.Provider_admission] reports each request that found every
    permit of its account held and queued. {!install} turns each report into
    one [masc.provider_admission.waited] event on the MASC bus; the relay
    writes it to [agent-core-events] and the dashboard SSE stream.
    Immediate grants, cancelled waits and scheduler-only seats are absent.
    A queued race reports the winning endpoint once, when one wins. *)

val install : sw:Eio.Switch.t -> Agent_core.Event_bus.t -> unit
(** Publish every reported wait to the bus until [sw] is released, when
    this observer is removed. Publishing adds the event to each subscriber's
    queue under the bus's mutexes and never waits for a subscriber to read
    it, so the reporting request is held only for that.

    Payload: [provider_id] (string or null), [kind], [model],
    [admission_class] (["priority"], ["standard"] or ["background"]),
    [waited_ms] (number or null when no clock could measure it) and
    [outcome] (["granted"] or ["expired"]). Waits inside a memory walk
    also carry its [lane] and [operation] from {!Memory_lane_usage}.
    A grant can still end without dispatch. *)
