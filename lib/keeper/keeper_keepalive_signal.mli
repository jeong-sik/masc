open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile

val record_tool_skipped : tool_name:string -> reason_code:string -> unit

val register_record_tool_skipped :
  (tool_name:string -> reason_code:string -> unit) ->
  unit

val record_execute_output :
  keeper_name:string ->
  task_id:string option ->
  stdout:string ->
  stderr:string ->
  status:Yojson.Safe.t ->
  streamed:bool ->
  unit

val register_record_execute_output :
  (keeper_name:string ->
   task_id:string option ->
   stdout:string ->
   stderr:string ->
   status:Yojson.Safe.t ->
   streamed:bool ->
   unit) ->
  unit

val record_execute_stream_chunk :
  keeper_name:string -> stream_id:int -> stream:[ `Stdout | `Stderr ] -> string -> unit

val register_record_execute_stream_chunk :
  (keeper_name:string -> stream_id:int -> stream:[ `Stdout | `Stderr ] -> string -> unit) ->
  unit

val start_execute_stream :
  ?cwd:string ->
  ?sandbox_profile:string ->
  keeper_name:string ->
  stream_id:int ->
  task_id:string option ->
  command:string ->
  unit ->
  unit

val register_start_execute_stream :
  (?cwd:string ->
   ?sandbox_profile:string ->
   keeper_name:string ->
   stream_id:int ->
   task_id:string option ->
   command:string ->
   unit ->
   unit) ->
  unit

val record_execute_stream_start :
  keeper_name:string -> stream_id:int -> task_id:string option -> command:string -> unit

val register_record_execute_stream_start :
  (keeper_name:string -> stream_id:int -> task_id:string option -> command:string -> unit) ->
  unit

val record_execute_stream_end :
  keeper_name:string -> stream_id:int -> task_id:string option -> status:Yojson.Safe.t -> unit

val register_record_execute_stream_end :
  (keeper_name:string -> stream_id:int -> task_id:string option -> status:Yojson.Safe.t -> unit) ->
  unit

(** Heartbeat runtime guard helpers (Cycle 43).
    Each helper asserts its pre/postcondition through
    [Keeper_fsm_guard_runtime.wrap_unit] so invariant breaches increment
    [masc_fsm_guard_violation_total] and re-raise. *)
val pre_turn_complete_heartbeat : turn_running:bool ref -> unit
val post_turn_complete_heartbeat : turn_running:bool ref -> unit
val post_wakeup_signal : wakeup:Keeper_wake_flag.t -> unit

(** Outcome of an [interruptible_sleep] call. Mirrors the three terminal
    branches of the polling loop, so callers can distinguish an exact Keeper
    wake from the configured heartbeat cadence. *)
type sleep_outcome =
  | Stopped   (** [stop] atomic was observed [true] before the duration
                  elapsed. *)
  | Woken     (** [wakeup] transitioned [true -> false], or an active
                  [cadence_sleeping] handshake was consumed by a cadence
                  update; the caller should dispatch the next cycle. *)
  | Timeout   (** Full [duration] elapsed without [stop] or [wakeup]. *)

(** Whether a wakeup may end the sleep before its duration elapses.
    [Interrupt_on_wakeup] is the heartbeat default. Under
    [Serve_wakeup_after_duration] a wakeup raised during the sleep is consumed
    when the duration ends, so the tick happens once per signal, only later;
    [stop] ends either policy at once. Used for the provider backoff after a
    rate-limited or exhausted turn, where waking sooner only re-runs the same
    failing call (#34653). *)
type wake_policy =
  | Interrupt_on_wakeup
  | Serve_wakeup_after_duration

(** Sleep in short chunks so [stop_keepalive] or [wakeup_keeper] takes
    effect within ~chunk_sec instead of waiting for the full interval. *)
val interruptible_sleep :
  ?cadence_sleeping:bool Atomic.t ->
  ?wake_policy:wake_policy ->
  ?interrupt_when:(unit -> bool) ->
  clock:'a Eio.Time.clock ->
  stop:bool Atomic.t ->
  wakeup:Keeper_wake_flag.t ->
  (unit -> float) ->
  sleep_outcome
(** When [cadence_sleeping] is supplied, it is [true] only inside this sleep.
    A runtime cadence decrease consumes it with CAS, avoiding a queued wake
    during active cycle setup and closing both the duration-resolution and
    timeout-edge races. [duration] is resolved only after the handshake is
    visible. [interrupt_when], when supplied, revalidates the dependency of
    the wait at each existing sleep boundary. A true result returns [Woken]
    even under [Serve_wakeup_after_duration]; ordinary stimulus/cadence hints
    still cannot interrupt that policy. [stop] has precedence. *)

(** Wake up a specific keeper immediately.

    When [?stimulus] is given, the stimulus is durably appended to the keeper's
    Event Layer queue ([Keeper_registry_event_queue.enqueue]) independently of
    lifecycle phase. The wake hint is sent only to a lifecycle-admitted Running
    Keeper; inactive and paused lanes retain the durable event without a
    false delivery claim. If no live registry entry exists, callers
    must supply [base_path] so the payload can be persisted for replay. Callers
    that only need to break the keeper out of [interruptible_sleep] may omit the
    stimulus. *)
val wakeup_keeper :
  ?base_path:string ->
  ?stimulus:Keeper_event_queue.stimulus ->
  string -> unit

val wake_registered_keeper :
  ?stimulus:Keeper_event_queue.stimulus -> Keeper_registry.registry_entry -> unit

val wakeup_relevant_keeper_for_board_signal :
  ?dispatch_attention:(Keeper_board_attention_candidate.candidate list -> unit) ->
  ?dispatch_discoverable_post:(Board_dispatch.board_signal -> unit) ->
  config:Workspace.config -> Board_dispatch.addressed_board_signal -> unit
(** Route typed immediate audiences to durable Keeper stimulus queues.
    [dispatch_discoverable_post] reserves and asynchronously admits normal
    discoverable posts to one event batch. Owners retain durable cursor catchup.
    Without that callback, established owners use their cursor and only initial
    cursor fallbacks persist on the producer fiber. *)

(** The last durations of one keepalive stage, in milliseconds. *)
type stage_ring

(** Per-stage timing for Phase 0 profiling. Presence and snapshot run on the
    chores clock, board and turn on the event line requester, so each stage
    keeps its own ring. *)
type stage_timing = {
  presence : stage_ring;
  snapshot : stage_ring;
  board : stage_ring;
  turn : stage_ring;
}

val stage_timing_ring_size : unit -> int

val create_stage_timing : unit -> stage_timing
(** Empty rings of [stage_timing_ring_size ()] samples each. The size is
    read here; a changed setting reaches it after the server restarts. *)

val record_stage : stage_ring -> started:float -> finished:float -> unit
(** Keep one run of a stage; a full ring drops its oldest sample. *)

val stage_timing_to_json : stage_timing -> Yojson.Safe.t
(** p50, p95, max and sample count per stage. A stage with no sample is
    [`Null], and so is the whole value before any stage has one. *)

val format_since_last_scheduled_autonomous : int option -> string

type periodic_cadence = Initial_due of float | After_periodic of float
val periodic_remaining : now:float -> interval:float -> periodic_cadence -> float
val periodic_is_due : now:float -> interval:float -> periodic_cadence -> bool
val consume_periodic : now:float -> periodic_cadence

(** {1 Unified Reactive/Proactive Wake Policy & Queue Circulation} *)

include module type of struct include Keeper_stimulus_wake_policy end

(** Adaptive spontaneous idle backoff ladder: one, two and four times the
    heartbeat's base interval ({!adaptive_idle_interval}). The constructor
    names are those three intervals for a 30-minute base. *)
type idle_backoff_stage =
  | Idle_30m
  | Idle_1h
  | Idle_2h

type adaptive_idle_state

val stagger_offset_sec : keeper_name:string -> tick_interval_sec:float -> float
val next_staggered_tick :
  now:float -> keeper_name:string -> tick_interval_sec:float -> float

val next_turn_tick_opt : now:float -> keeper_name:string -> float option
(** The next tick boundary for the Keeper after [now], on the tick length the
    runtime.toml [heartbeat.turn_tick_sec] names. [None] when the tick is off. *)

val next_turn_tick : now:float -> keeper_name:string -> float
(** [next_turn_tick_opt] without the option: [now] when the tick is off, so an
    at_tick wake is due at once. *)

val wait_with_pending_at_tick :
  now:float -> next_tick:float option -> periodic_wait:float -> float
(** How long a cycle waits when an at_tick input is pending and the cycle did
    not pull its boundary: the earlier of the periodic wait and the next tick,
    or the periodic wait alone when the tick is off. *)

val notify_at_tick_pending :
  base_path:string -> keeper_name:string -> now:float -> unit -> unit
(** Record an in-memory tick deadline for a Keeper when an [At_tick] stimulus
    arrives so a long adaptive-idle sleep wakes at [next_turn_tick] without
    disk polling or an immediate wake storm. *)

val at_tick_deadline_opt : base_path:string -> keeper_name:string -> float option
val at_tick_due : base_path:string -> keeper_name:string -> now:float -> bool
val clear_at_tick_pending : base_path:string -> keeper_name:string -> unit

val adaptive_idle_interval :
  base_interval_sec:float -> idle_backoff_stage -> float

(** When a lane that has just started runs the first cycle that no input asks
    for. *)
type first_self_wake =
  | At_launch  (** One Keeper was created, resumed or started again. *)
  | At_next_tick
      (** A server start brings up every Keeper together, so each one waits for
          its own place on the tick grid. A row in its queue that wakes at once
          does not wait for that. *)

val next_self_wake_tick :
  now:float -> keeper_name:string -> base_interval_sec:float -> float
(** The Keeper's next place on the tick grid after [now], both on the wall
    clock. With the tick off the grid is the one of the self-wake interval. *)

val adaptive_idle_init : first_due:float -> adaptive_idle_state
(** [first_due] is on the monotonic clock that the lane keeps for its cadence. *)
val adaptive_idle_apply :
  now:float -> Keeper_cycle_laws.Cadence.action -> adaptive_idle_state -> adaptive_idle_state
(** Apply the cycle decision to this Keeper's monotonic boundary, first
    reaction time, backoff stage and activity since the last self-wake. *)

val adaptive_idle_after_self_wake :
  now:float -> adaptive_idle_state -> adaptive_idle_state
(** A self-wake served the due boundary. The stage returns to [Idle_30m] when a
    reaction ran since the previous self-wake, and otherwise advances one step
    up to [Idle_2h]. The turn's result does not matter: a failed self-wake
    backs off the same way. *)

val adaptive_idle_after_served_boundary :
  now:float -> adaptive_idle_state -> adaptive_idle_state
(** A completed due schedule served the boundary (#54338). The stage returns to
    [Idle_30m] and the next self-wake is one start interval after [now]. A
    schedule served alone preserves any earlier reaction. When both run,
    use {!adaptive_idle_after_reaction_at_boundary}. *)

val adaptive_idle_after_reaction_at_boundary :
  now:float -> adaptive_idle_state
(** A reaction served a periodic boundary or a due schedule. The stage
    returns to [Idle_30m], the next self-wake is one start interval after
    [now], and that self-wake sees the reaction. *)

val adaptive_idle_pull_in_on_reactive :
  now:float -> adaptive_idle_state -> adaptive_idle_state
(** A reaction cycle off the boundary, whether its turn finished or failed. The
    stage returns to [Idle_30m]. The first self-wake keeps its startup time
    and sees the reaction. Later deadlines move to
    [min next_spontaneous_at (now + start)], so a boundary that came due
    during the reaction is still served. *)
val adaptive_idle_stage : adaptive_idle_state -> idle_backoff_stage
val adaptive_idle_hold_stage : now:float -> adaptive_idle_state -> adaptive_idle_state
val adaptive_idle_due_at : base_interval_sec:float -> adaptive_idle_state -> float
val adaptive_idle_remaining : now:float -> base_interval_sec:float -> adaptive_idle_state -> float
val adaptive_idle_is_due : now:float -> base_interval_sec:float -> adaptive_idle_state -> bool
