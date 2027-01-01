(** One walk over an exact lane's slots, one slot per step.

    RFC exact-lane-walks-one-slot-list sections 3.3, 3.5 and 3.6. A lane
    gives the walk its slots in the order it wants them walked (declared
    order with the Keeper's preference applied), what each slot is, and how
    one slot is visited. Before every step the walk orders the slots that
    remain. Then it calls the first slot that can be called without
    waiting, whatever its kind, among the slots nothing rests, and visits
    one slot per step until a slot answers, a visit stops the walk, or no
    slot remains.

    A busy slot is not a failed one. While another slot can be called the
    walk goes past it, and when none can the walk waits for its seat. So an
    exhausted walk had a failure or a stated time from every slot.

    Three things end a walk early. A visit answers [Stop], or [on_failed] or
    [on_advance] answers an [Error], because masc failed to record its own
    fact. Or [await_stop] returns while the walk waits for a seat. Or the
    fiber is cancelled. Every other failure of a slot moves on to the next
    slot. *)

type kind =
  | Http  (** A catalog slot: an AGENT_CORE flow sends it. *)
  | Cli  (** An official client slot: a one-shot runs it. *)

(** How a slot takes a seat. *)
type seats =
  | Seats_of of Llm_provider.Provider_admission.seat_source
      (** The visit holds one seat of this source while it runs. *)
  | Refused_before_seat
      (** The lane refuses the slot before any request, so its visit sends
          nothing, needs no seat, and fails with the reason. The walk visits
          it without waiting when no slot with seats ahead of it has a free
          one. *)

type 'slot wait =
  { queues : ('slot list * Llm_provider.Slot_scheduler.wait_snapshot) list
      (** The slots sharing each initial wait and that scheduler's
          occupancy just before joining. *)
  ; held_count : int  (** Slots passed on a stated deadline in this walk. *)
  ; postponed_count : int  (** Other candidates the current offer left for later. *)
  }

val map_wait : ('a -> 'b) -> 'a wait -> 'b wait
(** Keep only the slot information the reader needs. *)

type wait_end = Seat_granted | Wait_stopped
(** A grant can still be held on rechecking the provider deadline.
    [Wait_stopped] means [await_stop] won with no seat. *)

(** How one visit ended. *)
type ('value, 'failure, 'stop) visit_end =
  | Answer of 'value  (** The slot answered and the lane accepted the value. *)
  | Advance of 'failure  (** The slot failed; the walk moves on. *)
  | Stop of 'stop  (** masc failed to record its own fact; the walk ends. *)

(** A slot that is out of the walk. *)
type ('slot, 'failure) ruled_out =
  | Held of
      { slot : 'slot
      ; until : float
      }
      (** Not called: its provider stated a time, [until] in Unix epoch
          seconds, before which it is not to be called. *)
  | Failed of
      { slot : 'slot
      ; failure : 'failure
      }
      (** Called, and it failed. *)

(** What happened to one slot the walk did not end on. *)
type ('slot, 'failure) passed =
  | Ruled_out of ('slot, 'failure) ruled_out
  | Seats_full of 'slot
      (** Not called: its seats were all taken when the walk ended on a
          later slot. *)

type standing =
  | Every_slot_resting
      (** The walk passed at least one slot, and every slot it passed was
          held or failed on a refusal of its account's standing
          ([rests]). *)
  | Not_every_slot_resting

val standing : rests:('failure -> bool) -> ('slot, 'failure) ruled_out list -> standing
(** The same standing that [walk] reports on exhaustion. When a lane fits
    inputs before sending, evaluate the final outcome of each slot once. *)

(** [passed] lists every slot the walk passed, in the order it passed them.
    An exhausted walk ruled out every slot: a busy one stays in the walk until
    it is called or held. *)
type ('slot, 'value, 'failure, 'stop) walk_result =
  | Answered of
      { slot : 'slot
      ; value : 'value
      ; passed : ('slot, 'failure) passed list
      }
  | Exhausted of
      { passed : ('slot, 'failure) ruled_out list
      ; standing : standing
      }
  | Stopped of
      { slot : 'slot
      ; stop : 'stop
      ; passed : ('slot, 'failure) passed list
      }
      (** [slot] is the slot the walk stopped at: the one visited, or the
          one [on_advance] was about to move to. When [on_failed] stopped the
          walk, it is the slot that failed, and [passed] does not list it.
          When [await_stop] stopped it, it is the first of the slots the walk
          waited for. That slot was not called. *)

(** Walk [slots] in the order given.

    {b Order.} Before every step the walk splits the slots that remain at
    [now ()] with {!Runtime_candidate_standing.split_exact}, reading each
    slot's [quota_scope_of] and [candidate_backpressure_of]. Equal slot
    values at distinct positions are separate visits. A failed visit leaves
    the surviving positions in declaration order for the next observation,
    including positions that were resting at the previous observation. A slot the
    split holds is passed as [Held] and not called in this walk. A slot
    resting on a rest MASC chose waits behind every slot nothing rests: the
    walk chooses among the resting slots only when no slot nothing rests
    remains, because each was called and failed, or there was none. Its
    provider gave no time, so that call tells whether the rest is over. The
    split reads one list: kind plays no part, so a CLI slot declared ahead
    of an HTTP slot is walked ahead of it.

    {b Seats.} Among the slots it chooses from, up to the first
    [Refused_before_seat] one, the walk calls the first whose source gives
    a seat at once ({!Llm_provider.Provider_admission.take_first_seat_until}).
    It does not resolve a later seat source once a seat is available.
    Use [visit] and [on_pass] for receipts. [seats] is a lookup only.
    When none does, it visits that refused slot, without a seat. When no
    slot is refused, it waits on the sources of all of them and calls the
    slot whose seat comes first
    ({!Llm_provider.Provider_admission.take_first_seat}). After this wait
    the walk reads {!Runtime_candidate_standing.stated_until} again for
    the granted slot, at a fresh [now ()], before [on_advance] or [visit].
    If a provider deadline now holds it, the walk returns its seat, passes
    that position as [Held] and chooses again among the survivors. A hold
    is no failure. The previous failure still names the next move and no
    busy position is spent. A rest without a provider date does not veto
    the grant. Immediate grants and refusals keep the original observation.

    A resting slot's free seat does not end that wait: an account that refuses every
    request at once keeps its seat free. The busy slots ahead of the called
    one were asked nothing. When its visit fails they stay in the walk, and
    a later step takes their seats or waits for them. When its visit ends
    the walk they are passed as [Seats_full], except beside a refused slot,
    which took no seat in their place. Kind plays no part.

    {b Visit.} The seat goes to [visit] and is returned when the visit
    ends: answered, failed, stopped or raised. A visit may hand the seat on
    to a flow that returns it earlier; a seat returned twice is returned
    once.

    {b After a failed visit.} Two callbacks hear of the failure, because the
    wait for the next seat has no limit and lies between them.

    [on_failed ~failed] runs first, as soon as the visit has ended, when
    slots remain: before the next step's order, before any wait, and with no
    seat held. The call is over, so a lane whose durable record says that a
    call is in flight takes that back here. An [Error] ends the walk as
    [Stopped] at the slot that failed. It does not run for the failure that
    leaves no slot, because the walk then ends at once. It does run when the
    next order holds every slot that remains.

    [on_wait] observes a step that found every offered seat busy. It
    runs before queuing, with no seat held, and must not block.
    [on_wait_end] reports one result for that whole offer across all its
    queues. Monotonic time runs from after [on_wait] until the choice
    returns, before rechecking the provider or calling the slot. An
    immediate choice, cancellation or exception has no wait result. The
    observer must not block and may run while the seat is held.

    [await_stop], when given, runs beside each wait, for a lane whose
    question can end before a seat frees. When it returns, the walk leaves
    every line it stands in, calls nothing more and ends as [Stopped] with
    that value. A seat that comes at the same moment is used or given back.
    When it is used, the visit says what the lane's record holds.
    [await_stop] has no say while a slot is being visited, and none when a
    seat is free at once.

    [on_advance ~failed ~next] runs once the walk has the seat of the slot it
    calls next, and while it holds that seat: it records the move with the
    last failure and the slot about to be called. An [Error] ends the walk as
    [Stopped] at [next].

    {b Passes.} [on_pass] hears of each slot the walk passes when it
    passes it, in the order of [passed]: a held slot when the initial order
    or the check after a wait sets it aside, a failed slot after its visit
    and [on_failed], and a full slot after the visit that ended the walk. A visit that is cancelled or
    raises ends it too: the full slots ahead of it are heard before the
    exception goes on. An exception of [on_pass] would take its place. The
    walk holds no seat while [on_pass] runs. A lane records its run there.

    Cancellation propagates, and a seat the walk holds is returned. *)
val walk
  :  ?await_stop:(unit -> 'stop)
  -> ?on_wait:('slot wait -> unit)
  -> ?on_wait_end:(wait_end -> elapsed_ms:float -> unit)
  -> ?background_flow:Llm_provider.Slot_scheduler.background_flow
  -> now:(unit -> float)
  -> quota_scope_of:('slot -> Runtime_quota_window.scope option)
  -> candidate_backpressure_of:('slot -> Runtime_candidate_backpressure.candidate option)
  -> seats:('slot -> seats)
  -> visit:
       ('slot
        -> Llm_provider.Provider_admission.seat option
        -> ('value, 'failure, 'stop) visit_end)
  -> on_failed:(failed:'failure -> (unit, 'stop) result)
  -> on_advance:(failed:'failure -> next:'slot -> (unit, 'stop) result)
  -> on_pass:(('slot, 'failure) passed -> unit)
  -> rests:('failure -> bool)
  -> 'slot list
  -> ('slot, 'value, 'failure, 'stop) walk_result
