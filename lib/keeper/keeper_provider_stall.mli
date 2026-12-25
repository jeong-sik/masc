(** Tells a provider call that stopped answering from one that is working, waiting for a person, or yielded. *)

(** A reading of the keeper's live in-turn progress signal (#28417).

    What the stall decision needs, read by the caller so this module decides
    without depending on [Keeper_registry] or on the approval registry. *)
type provider_progress_sample =
  { last_progress_at : float
        (** Unix timestamp of the most recent in-turn progress signal. *)
  ; active_tool_count : int
        (** Tools issued but not yet completed; non-zero means work in
            flight, not a stall. *)
  ; awaiting_approval : bool
        (** Whether a call from this keeper is parked at the approval gate.

            Held calls raise neither signal above: the gate runs at
            [pre_tool_use] and the event that raises [active_tool_count] is
            published after it. So a keeper waiting on a person reads as a
            provider that stopped answering, and the attempt is cancelled and
            filed against the provider. The wait carries its own bound, so
            excluding it here leaves nothing unbounded. *)
  }

type provider_lease_phase =
  | Provider_active_since of float
  | Provider_yielded
(** Invocation-local main-provider lease observation, not tool completion or
    a persisted lifecycle state. *)

val provider_lease_stalled :
  lease_phase:provider_lease_phase
  -> now:float
  -> threshold_sec:float
  -> attempt_started_at:float
  -> permit_wait:Llm_provider.Provider_admission.permit_wait
  -> sample:provider_progress_sample option
  -> bool
(** A yielded main-provider lease cannot be stalled. On reacquisition, the
    no-progress window starts no earlier than that reacquisition, including
    when the asynchronous registry sample is absent or stale. *)

val attempt_stalled :
  now:float
  -> threshold_sec:float
  -> attempt_started_at:float
  -> permit_wait:Llm_provider.Provider_admission.permit_wait
  -> sample:provider_progress_sample option
  -> bool
(** The stall verdict for a running provider attempt (#28417), pure in its
    inputs so it is testable without Eio or a registry.

    Never stalled while [permit_wait] is [Waiting_for_permit]: a bounded wait
    for the binding's admission permit is queueing with a deadline of its
    own, and Agent Core writes the cell for no other kind of wait, so
    standing down for it leaves nothing unbounded and lets the admission
    bound alone end it, as [Queue]. [Wait_settled_at] is the instant that
    wait ended, and the verdict counts from it: the attempt's own budgets
    start there, so the silence that is a stall is the silence after it.

    With a [sample], the attempt is stalled when no tool is in flight AND the
    last progress signal is older than [threshold_sec]. A tool call that runs
    for minutes refreshes no progress signal while it runs, so tools in
    flight count as work.

    With [sample = None] (probe absent, or no live turn observation), the
    verdict falls back to elapsed time since [attempt_started_at] — the
    pre-#28417 behaviour, so a lost progress signal cannot silently disable
    enforcement. *)

val observe_provider_lease : now:(unit -> float) -> on_yield:(unit -> unit) option -> on_resume:(unit -> unit) option -> provider_lease_phase Atomic.t * (unit -> unit) * (unit -> unit)

type 'a watched =
  | Finished of 'a
  | Stalled of { at : float }

val run_unless_stalled :
  clock:[> float Eio.Time.clock_ty ] Eio.Time.clock ->
  threshold_sec:float ->
  probe:(unit -> provider_progress_sample option) ->
  lease_phase:provider_lease_phase Atomic.t ->
  permit_wait:Llm_provider.Provider_admission.permit_wait Atomic.t ->
  (unit -> 'a) ->
  'a watched
(** Run the attempt beside a watchdog that asks {!provider_lease_stalled} every
    few seconds, and cancel whichever is still going when the other ends. A
    fiber has to ask: a plain timeout only counts elapsed time, and the verdict
    depends on the Keeper's progress.

    An outer cancellation goes through unchanged. Agent Core's own idle and
    body timeouts come back as values inside ['a], so neither is mistaken for
    this deadline. *)
