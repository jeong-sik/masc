(** Per-Keeper Board-attention judgment worker.

    MASC owns candidate membership, domain judgment state, and the durable
    records of each walk: the bind before a slot is called and the move to the
    next slot. The shared walk ({!Exact_lane_walk}) chooses and calls the
    slots. Process-local wakes only request another durable inspection. *)

(** Why the worker did not record the bind or the move a walk asked for. *)
type record_failure =
  | Record_refused of string
      (** The ledger refused the row: the durable progress is what it was
          before the call. The root is blocked as a durable invariant. *)
  | Record_unconfirmed of string
      (** The row is visible, and its fsync is not confirmed. The root is
          blocked as [Exact_execution_quarantined] with that row's
          progress. *)

type contention =
  { keeper_name : string
  ; partition_id : string
  ; generation : Keeper_board_attention_partition.Generation.t
  }

(** How one pass left a [Failed] root's failure (RFC R4). *)
type failed_root_delivery =
  | Failure_delivered_and_settled
      (** The candidate is [Consumed] and the root [Settled]: the event went
          to the Keeper queue, or the failure was consumed without one. *)
  | Failure_waiting_for_delivery
      (** The queue refused the event or the parent post could not be read.
          The candidate stays [Judgment_failed], the root [Failed], and the
          next drain tries again. *)
  | Failure_kept_on_root
      (** The ledger does not show the candidate, so the root keeps the
          failure. No timer helps: the row is gone or behind unreadable
          rows. *)

type step =
  | Idle
  | Contended of contention
  | Rescan_later of contention
  | Judgment_completed of
      { candidate_id : string
      ; owner_wake : Keeper_registry.exact_wakeup_outcome
      }
  | Candidate_already_consumed of { candidate_id : string }
  | Partition_blocked of
      { candidate_id : string
      ; reason : Keeper_board_attention_partition.blocked_reason
      }
      (** masc could not record its own fact, and the root went [Blocked]
          for [reason]. The candidate keeps its status and nothing walks it
          again. *)
  | Partition_failed of
      { candidate_id : string
      ; detail : string
      ; delivery : failed_root_delivery
      }
      (** The walk passed every slot and not every slot it passed rested.
          The root is [Failed] and the candidate records the failure with
          the last visit the walk bound. The failure then goes to the Keeper
          in place of a judgment and the root settles; [delivery] says how
          far it got. [detail] is the walk's sentence, the one its run record
          closed with. *)
  | Judgment_deferred of
      { candidate_id : string
      ; detail : string
      }
      (** Every slot the lane walked refused for its account's standing or
          was busy: an HTTP rate limit, quota, full capacity or payment
          refusal, or an HTTP slot passed over while all its seats were held,
          then a typed CLI quota or usage-limit refusal. The partition is [Ready] again at the
          next generation and the candidate stays Pending.
          [detail] is the lane's sentence, the one its run record closed
          with. *)
  | Registry_fenced
      (** A runtime configuration write held the exact-output registry while
          the oldest root that needs the lane prepared. Nothing was claimed
          and the partition stays [Ready]. *)

type retry_reason =
  | Exact_claim_contended
  | Selected_generation_changed

type drain_progress =
  { judgments : int
  ; steps : int
  }
(** What one drain did before it stopped: [judgments] counts candidates that
    produced a judgment, [steps] every loop iteration including visits that
    found the candidate already consumed or its partition blocked. A wake that
    finds an empty partition carries zeroes, which is what separates it from a
    drain that did work — the verdict alone cannot. *)

type drain_outcome =
  | Drained of drain_progress
  | Retry_later of
      { contention : contention
      ; reason : retry_reason
      ; progress : drain_progress
      }
  | Lane_deferred of
      { candidate_id : string
      ; progress : drain_progress
      }
  | Awaiting_registry_fence of { progress : drain_progress }
  | Failure_delivery_waiting of
      { candidate_id : string
      ; progress : drain_progress
      }
(** [Drained] clears the contention re-arms; [Retry_later] keeps the durable
    partition undrained and re-arms the contention timer, so the same worker
    re-inspects it (see [apply_drain_rearm]). A generation that moved under the
    worker arrives here as [Retry_later { reason = Selected_generation_changed }]
    and is retried, not abandoned. The ledger stays the work authority in both
    cases. Both carry the progress made before the verdict: contention after
    ten judgments is not the same event as contention on the first visit.

    [Lane_deferred] ends the drain at the first [Judgment_deferred] step: the
    deferred root is the oldest Ready root that needs the lane, so another
    iteration would claim it straight back into the same exhausted lane.
    Ready roots that need no lane call (their candidate is already judged,
    consumed, failed or absent) are claimed before any root that does,
    so they never wait behind it. One worker-owned delayed wake, using the
    existing maintenance pulse interval, reinspects the Ready root even if
    no further Board signal arrives. A Board signal, resume, or process start
    may wake it sooner.

    [Awaiting_registry_fence] ends the drain at the first [Registry_fenced]
    step and arms no timer. The worker subscribes to the Board lane for its
    whole run, and the end of the configuration write wakes every subscriber
    once {!Runtime_exact_output_registry.current} has refused a reader.

    [Failure_delivery_waiting] is a drain that would have been [Drained]
    while a failure delivery it tried waits ([Failure_waiting_for_delivery]);
    [candidate_id] is the first such candidate. It arms the same
    maintenance-pulse wake as [Lane_deferred], so a quiet Board does not
    leave the failure undelivered. *)

type rearm_schedule =
  | Rearm_scheduled of { delay_s : float }
  | Rearm_deduplicated of { delay_s : float }

type settlement =
  | No_completed_partition
  | Partition_settled of
      { candidate_id : string
      ; continuation_wake : Keeper_registry.wakeup_outcome option
      }
  | Completed_partitions_held of
      { held : int
      ; continuation_wake : Keeper_registry.wakeup_outcome option
      }
      (** The walk settled nothing: each of the [held] captured members
          records a judgment its candidate refused, or names a candidate the
          ledger cannot read, and stays [Completed]. *)

type wake_skip_reason =
  | Keeper_paused
  | Keeper_meta_absent
  | Keeper_meta_read_failed of string

type wake_admission =
  | Wake_admitted
  | Wake_skipped of wake_skip_reason
(** Checked once per wake, before any partition I/O, from the Keeper meta the
    heartbeat reads before dispatch. A paused, absent, or unreadable meta skips
    the whole drain for that wake and leaves the ledger untouched. A committed
    resume re-wakes the worker
    ([Keeper_board_attention_worker_wake.request_after_resume]), so Board work
    recorded during the pause drains after resume. *)

type fatal_stage =
  | Registration
  | Process_start_recovery
  | Durable_drain
  | Control_loop

type fatal_error =
  { stage : fatal_stage
  ; detail : string
  }

val fatal_error_to_string : fatal_error -> string

val run :
  sw:Eio.Switch.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  net:Eio_context.eio_net option ->
  base_path:string ->
  keeper_name:string ->
  (unit, fatal_error) result
(** Register and run the wake-driven worker until [sw] is cancelled. The clock
    is forwarded to the walk. MASC owns no execution-target policy.
    Pre-claim exact setup refusals defer and rearm at the maintenance pulse
    interval; durability errors end this lifecycle instead of awaiting another
    wake. Exact claim contention schedules one generation-keyed delayed wake on
    the worker switch; it never recursively claims a sibling in the same turn.
    Cancellation performs no partition I/O: process-start recovery returns every
    cut claim, bound or not, to [Ready]. Process recovery
    ownership is released when the lifecycle ends or is cancelled. *)

val settle_completed_snapshot :
  base_path:string ->
  keeper_name:string ->
  ?on_captured:(base_path:string ->
                keeper_name:string ->
                completed:Keeper_board_attention_partition.t list -> unit) ->
  ?yield:(unit -> unit) ->
  unit ->
  (settlement, string) result
(** Owner-admission boundary. Capture the ordered completed partitions once,
    then durably settle that finite snapshot, cooperatively yielding between
    records — the between-members point runs [?yield], [Eio_guard.fair_yield]
    by default, so other fibers remain runnable while the walk holds the
    owner turn. Newly completed judgments remain for a continuation wake.
    Stop at the first failed transition and leave later members untouched. A
    delivery failure retains its evidence without consuming the candidate; if
    delivery committed before partition settlement failed, replay preserves
    that effect. A member whose candidate already records another judgment
    ([Keeper_board_attention_candidate.Judgment_conflict]), or whose
    candidate is not among the readable rows of a ledger holding rows the
    decoder refused ([Keeper_board_attention_candidate.Candidate_unreadable]),
    is not a failed transition: it stays [Completed], the walk logs it as an error and goes on
    to the next member, and it does not count toward the continuation wake,
    because the same refusal would answer that wake. The returned candidate
    id is the last settled member. A
    sync-unconfirmed completion must pass explicit confirmation before
    delivery. This function never invokes AGENT_CORE.
    [?on_captured] fires exactly once, immediately after the capture and
    before any member is settled, so a test can land a new completion or
    observe the walk in that gap deterministically. [?yield] is the test seam
    for the between-members cooperative point: a test passes a counting
    substitute so the walk's fairness contract is observable without timing.
    Production passes no hooks. *)

module For_testing : sig
  type exact_callback = Bind_visit | Record_advance

  val process_next_exact_with_write_outcome :
    map_write_outcome:
      (exact_callback -> Keeper_board_attention_partition.exact_write_outcome ->
       Keeper_board_attention_partition.exact_write_outcome) ->
    clock:_ Eio.Time.clock ->
    net:Eio_context.eio_net option ->
    now:(unit -> float) ->
    worker_epoch:Keeper_board_attention_partition.Worker_epoch.t ->
    base_path:string ->
    keeper_name:string ->
    (step, string) result
  (** Runs the production worker and exact flow. Only the successful partition
      write's durability outcome at the named callback boundary is replaced;
      partition selection, validation, persistence, error classification and
      the walk's dispatch remain real. This is semantic fault injection, not a
      physical fsync failure. Production leaves write outcomes unchanged. *)

  type rearm_scheduler
  type deferred_rearm_scheduler

  val deliver_and_settle_completed :
    base_path:string ->
    keeper_name:string ->
    Keeper_board_attention_partition.t ->
    (Keeper_board_attention_partition.t, string) result
  (** The settlement half of [signal_completion]: durably delivers the
      completed judgment to the candidate and settles the partition. Exposed
      so a test can reproduce the writes of a settlement without standing up
      the full worker lifecycle. The owner walk makes the same writes for a
      judgment the candidate accepts. A refused judgment is an [Error] here,
      while the owner walk holds that member. *)

  val prunes_and_read :
    base_path:string ->
    keeper_name:string ->
    ?hook:(unit -> unit) ->
    ?before_receipt_prune:(unit -> unit) ->
    unit ->
    (Keeper_board_attention_candidate.candidate list, string) result
  (** The wake's two prunes followed by the candidate-list read, as one
      seam. [?hook] fires immediately before the first prune, so a test can
      land an owner settlement (which runs without the worker lock) in
      exactly the gap the read position defines — the prune/settlement
      overlap of #41506. [?before_receipt_prune] fires immediately before
      the settled-receipt prune, covering a candidate read that sits between
      the two prunes: a settlement landed there consumed X while the read
      between the prunes already ran, so the stale list names X as Judged
      and minting roots over it raises a fresh Ready root over the settled
      partition. Production passes no hooks. *)

  val deliver_failed_roots :
    base_path:string ->
    keeper_name:string ->
    (string option, string) result
  (** The pass each drain starts with: every [Failed] root records its
      failure on its candidate, delivers it once, and settles. Returns the
      first candidate whose delivery waits ([Failure_waiting_for_delivery]).
      Exposed so a test can drive it without standing up the full Eio worker
      lifecycle. *)

  val drain_outcome_label : drain_outcome -> string
  (** The drain verdict as one token, as logged. Retry_later keeps its reason
      so a worker stuck on a moved generation is distinguishable from one
      losing a claim race. *)

  val drain_outcome_progress : drain_outcome -> drain_progress
  (** The work counts the outcome carries, as logged. *)

  val drain_outcome_log_level : drain_outcome -> Log.level
  (** The level the drain line is emitted at, derived from the outcome.
      [Retry_later] leaves the partition undrained, so it is not routine. *)

  val process_next_exact
    :  clock:_ Eio.Time.clock
    -> net:Eio_context.eio_net option
    -> now:(unit -> float)
    -> worker_epoch:Keeper_board_attention_partition.Worker_epoch.t
    -> base_path:string
    -> keeper_name:string
    -> (step, string) result
  (** Exercise the production prepare/execute/result projection path. *)

  val process_next_with_claim_ready_exact :
    claim_ready_exact:
      (now:float ->
       worker_epoch:Keeper_board_attention_partition.Worker_epoch.t ->
       base_path:string ->
       keeper_name:string ->
       partition_id:string ->
       generation:Keeper_board_attention_partition.Generation.t ->
       (Keeper_board_attention_partition.t option, string) result) ->
    now:(unit -> float) ->
    worker_epoch:Keeper_board_attention_partition.Worker_epoch.t ->
    base_path:string ->
    keeper_name:string ->
    prepare:
      (Keeper_board_attention_candidate.candidate ->
       ( 'prepared
       , Keeper_board_attention_exact_flow.setup_error )
       result) ->
    execute:
      (before_visit:
         (Keeper_board_attention_partition.visit -> (unit, record_failure) result) ->
       on_advance:
         (left:Keeper_board_attention_partition.slot ->
          next:Keeper_board_attention_partition.slot ->
          (unit, record_failure) result) ->
       'prepared ->
       ( Keeper_board_attention_candidate.judgment
       , record_failure Keeper_board_attention_exact_flow.execution_error )
       result) ->
    (step, string) result
  (** Test seam for deterministic exact-claim conflicts. Production always uses
      [Keeper_board_attention_partition.claim_ready_exact]. *)

  val process_next :
    now:(unit -> float) ->
    worker_epoch:Keeper_board_attention_partition.Worker_epoch.t ->
    base_path:string ->
    keeper_name:string ->
    prepare:
      (Keeper_board_attention_candidate.candidate ->
       ( 'prepared
       , Keeper_board_attention_exact_flow.setup_error )
       result) ->
    execute:
      (before_visit:
         (Keeper_board_attention_partition.visit -> (unit, record_failure) result) ->
       on_advance:
         (left:Keeper_board_attention_partition.slot ->
          next:Keeper_board_attention_partition.slot ->
          (unit, record_failure) result) ->
       'prepared ->
       ( Keeper_board_attention_candidate.judgment
       , record_failure Keeper_board_attention_exact_flow.execution_error )
       result) ->
    (step, string) result
  (** Inject one opaque-runtime exact-flow preparation and execution. The
      next Pending candidate is prepared before it is claimed; setup failure
      returns an error with the candidate still Pending and its partition Ready.
      The execution seam must invoke the supplied callbacks at the same boundaries
      as the walk: [before_visit] before a slot is called, [on_advance] before
      the next slot after a failed one. It exposes no target cause, receipt
      phase, or dispatch count. *)

  val drain_available :
    yield:(unit -> unit) ->
    now:(unit -> float) ->
    worker_epoch:Keeper_board_attention_partition.Worker_epoch.t ->
    base_path:string ->
    keeper_name:string ->
    prepare:
      (Keeper_board_attention_candidate.candidate ->
       ( 'prepared
       , Keeper_board_attention_exact_flow.setup_error )
       result) ->
    execute:
      (before_visit:
         (Keeper_board_attention_partition.visit -> (unit, record_failure) result) ->
       on_advance:
         (left:Keeper_board_attention_partition.slot ->
          next:Keeper_board_attention_partition.slot ->
          (unit, record_failure) result) ->
       'prepared ->
       ( Keeper_board_attention_candidate.judgment
       , record_failure Keeper_board_attention_exact_flow.execution_error )
       result) ->
    (drain_outcome, string) result
  (** Deliver the failures of [Failed] roots first ({!deliver_failed_roots}),
      then drain every currently claimable root. A walk that can have failed
      on its input fails its root and delivers the failure, masc's own record
      failure leaves the root [Blocked], and the drain goes on to the next
      root; completion durability failures return without re-entering
      AGENT_CORE. Exact claim
      contention returns [Retry_later] without recursive same-turn retry. A lane
      whose every slot refused for its account's standing returns [Lane_deferred] with
      the root [Ready] and its candidate Pending. *)

  val drain_available_with_process :
    waiting:string option ->
    yield:(unit -> unit) ->
    process:(unit -> (step, string) result) ->
    (drain_outcome, string) result
  (** [waiting] is the first candidate whose failure delivery waits from
      {!deliver_failed_roots}; the loop adds the ones its steps report. *)

  val make_contention_rearm_scheduler :
    fork:((unit -> unit) -> unit) ->
    sleep:(float -> unit) ->
    request:
      (unit ->
       (Keeper_board_attention_worker_wake.wake_result, string) result) ->
    unit ->
    rearm_scheduler

  val schedule_contention_rearm :
    rearm_scheduler -> contention -> rearm_schedule

  val reset_contention_rearms :
    rearm_scheduler -> keep:contention option -> unit

  val apply_drain_rearm :
    rearm_scheduler -> drain_outcome -> rearm_schedule option
  (** Deterministic seam for the run-owner delayed rearm scheduler. Production
      supplies a structured [Eio.Fiber.fork] on the worker switch and its
      monotonic clock. *)

  val make_deferred_rearm_scheduler :
    fork:((unit -> unit) -> unit) ->
    sleep:(float -> unit) ->
    request:
      (unit ->
       (Keeper_board_attention_worker_wake.wake_result, string) result) ->
    delay_s:float ->
    deferred_rearm_scheduler

  val schedule_deferred_rearm : deferred_rearm_scheduler -> unit
  val reset_deferred_rearm : deferred_rearm_scheduler -> unit
  val apply_deferred_rearm : deferred_rearm_scheduler -> drain_outcome -> unit
  (** The maintenance-pulse wake the worker arms or cancels after a drain:
      [Lane_deferred] and [Failure_delivery_waiting] arm it, every other
      verdict cancels it. *)
  val rearm_deferred_after_skipped_wake :
    deferred_rearm_scheduler -> wake_skip_reason -> unit

  val replay_completed_owner_wake :
    base_path:string ->
    keeper_name:string ->
    wake_owner:
      (base_path:string -> keeper_name:string -> Keeper_registry.wakeup_outcome) ->
    (Keeper_registry.wakeup_outcome option, string) result

  val with_process_recovery_claim :
    base_path:string -> keeper_name:string -> (bool -> 'a) -> 'a
  (** Run one lifecycle with process-recovery ownership when available, releasing
      that ownership on both normal return and exceptions. *)

  val wake_admission_of_meta_read :
    (Keeper_meta_contract.keeper_meta option, string) result -> wake_admission
  (** The per-wake pause decision over one meta read result. *)

  type drain_error =
    | Pre_claim_setup_unavailable of Keeper_board_attention_exact_flow.setup_error
    | Durable_drain_failed of string

  val drain_error_to_string : drain_error -> string

  val drain_available_typed :
    yield:(unit -> unit) ->
    now:(unit -> float) ->
    worker_epoch:Keeper_board_attention_partition.Worker_epoch.t ->
    base_path:string ->
    keeper_name:string ->
    prepare:
      (Keeper_board_attention_candidate.candidate ->
       ( 'prepared
       , Keeper_board_attention_exact_flow.setup_error )
       result) ->
    execute:
      (before_visit:
         (Keeper_board_attention_partition.visit -> (unit, record_failure) result) ->
       on_advance:
         (left:Keeper_board_attention_partition.slot ->
          next:Keeper_board_attention_partition.slot ->
          (unit, record_failure) result) ->
       'prepared ->
       ( Keeper_board_attention_candidate.judgment
       , record_failure Keeper_board_attention_exact_flow.execution_error )
       result) ->
    (drain_outcome, drain_error) result
end
