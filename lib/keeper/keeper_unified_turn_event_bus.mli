(** Turn-scoped AGENT_CORE event-bus state for [Keeper_unified_turn].

    This module owns the subscription, drain loop, and tool event tracker for a
    single keeper turn. It is intentionally private; [Keeper_unified_turn] keeps
    the public helper surface stable through [Keeper_unified_turn_types]. *)

type t

(** [on_pending_count_change] is invoked with the new [pending_tool_count]
    whenever a drain changes it. Used to mirror the in-flight
    tool count into the registry's live [turn_observation] so the supervisor
    sweep can exclude active tool execution from the no-progress window.
    Defaults to a no-op. *)
val create :
  ?event_bus:Agent_core.Event_bus.t
  -> ?on_pending_count_change:(int -> unit)
  -> keeper_name:string
  -> scope:Keeper_turn_scope.t
  -> unit
  -> t

(** The exact bus captured at subscription creation, for the turn's producer.
    This prevents a fallback slot change from separating producer and consumer. *)
val publishing_bus : t -> Agent_core.Event_bus.t option

val drain
  :  ?site:string
  -> t
  -> Keeper_turn_runtime_budget.turn_event_bus_summary

val integrity_error : t -> Agent_core.Error.t option
val tool_completed_count : t -> int
val coverage : t -> Turn_fsm_laws.ToolBus.coverage
(** Pending calls and any gaps through the latest drain, from one snapshot. *)

(** Current pending-tool count. [> 0] ⇔ the turn FSM is in
    [Awaiting_tool_result] — the count is the authoritative FSM value (see
    {!drain}). Terminal paths read this to record their exit transition
    from the state the turn was actually in, instead of assuming
    [Streaming]. *)
val pending_tool_count : t -> int

(** Poll under a live local switch when available. A turn without a
    poller still drains its subscription at {!unsubscribe}. *)
val start_background_drain
  :  clock:float Eio.Time.clock_ty Eio.Resource.t
  -> t
  -> unit

(** Join the drain worker and consume the tail before recording a stop. *)
val unsubscribe : ?stop:Keeper_turn_fsm.stop -> t -> unit

module For_testing : sig
  type fsm_transition =
    | Enter_awaiting
    | Leave_awaiting

  type event_bus_state =
    { summary : Keeper_turn_runtime_budget.turn_event_bus_summary
    ; tracker : Keeper_unified_turn_types.turn_tool_event_tracker
    ; pending_tool_count : int
    ; dropped : int
    }

  type drain_cancel_state =
    | Inactive
    | Active of Eio.Cancel.t
    | Closed

  val record_fsm_tool_transitions
    :  keeper_name:string
    -> Agent_core.Event_bus.event list
    -> int * fsm_transition list

  (** Test-only read accessor. *)
  val get_state : t -> event_bus_state

  (** Test-only read accessor. *)
  val get_drain_cancel : t -> drain_cancel_state

  (** Test-only write accessor. No production caller. *)
  val set_drain_cancel : t -> drain_cancel_state -> unit

  (** Test-only write accessor. No production caller. *)
  val exchange_drain_cancel : t -> drain_cancel_state -> drain_cancel_state

  (** The take-and-close step [unsubscribe] runs: atomically claims [Closed]
      and returns the displaced background drain handle (if any). *)
  val take_drain_cancel : t -> Eio.Cancel.t option
end
