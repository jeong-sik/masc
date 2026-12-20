(** One walk over an exact lane's slots, one slot per step.

    RFC exact-lane-walks-one-slot-list sections 3.3, 3.5 and 3.6. A lane
    gives the walk its slots in the order it wants them walked (declared
    order with the Keeper's preference applied), what each slot is, and how
    one slot is visited. Before every step the walk orders the slots that
    remain. Then it calls the first slot that can be called without
    waiting, whatever its kind, among the slots nothing rests, and visits
    one slot per step until a slot answers, a visit stops the walk, or no
    slot remains.

    Two things end a walk early. A visit or [on_advance] answers [Stop],
    because masc failed to record its own fact. Or the fiber is cancelled.
    Every other failure of a slot moves on to the next slot. *)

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

(** How one visit ended. *)
type ('value, 'failure, 'stop) visit_end =
  | Answer of 'value  (** The slot answered and the lane accepted the value. *)
  | Advance of 'failure  (** The slot failed; the walk moves on. *)
  | Stop of 'stop  (** masc failed to record its own fact; the walk ends. *)

(** What happened to one slot the walk did not end on. *)
type ('slot, 'failure) passed =
  | Held of
      { slot : 'slot
      ; until : float
      }
      (** Not called: its provider stated a time, [until] in Unix epoch
          seconds, before which it is not to be called. *)
  | Seats_full of 'slot
      (** Not called: its seats were full and a later slot gave a seat
          first. *)
  | Failed of
      { slot : 'slot
      ; failure : 'failure
      }
      (** Called, and it failed. *)

type standing =
  | Every_slot_resting
      (** The walk passed at least one slot, and every slot it passed was
          held, passed as full, or failed on a refusal of its account's
          standing ([rests]). A full slot was not asked anything: its
          account was busy, which says nothing about the request. *)
  | Not_every_slot_resting

(** [passed] lists every slot the walk passed, in the order it passed
    them. *)
type ('slot, 'value, 'failure, 'stop) walk_result =
  | Answered of
      { slot : 'slot
      ; value : 'value
      ; passed : ('slot, 'failure) passed list
      }
  | Exhausted of
      { passed : ('slot, 'failure) passed list
      ; standing : standing
      }
  | Stopped of
      { slot : 'slot
      ; stop : 'stop
      ; passed : ('slot, 'failure) passed list
      }
      (** [slot] is the slot the walk stopped at: the one visited, or the
          one [on_advance] was about to move to. *)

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
    remains, because each was called and failed or was passed as full, or
    there was none. Its provider gave no time, so that call tells whether
    the rest is over. The split reads one list: kind plays no part, so a CLI
    slot declared ahead of an HTTP slot is walked ahead of it.

    {b Seats.} Among the slots it chooses from, up to the first
    [Refused_before_seat] one, the walk calls the first whose source gives
    a seat at once ({!Llm_provider.Provider_admission.take_first_seat_until}).
    It does not resolve a later seat source once a seat is available.
    Use [visit] and [on_pass] for receipts. [seats] is a lookup only.
    When none does, it visits that refused slot, without a seat. When no
    slot is refused, it waits on the sources of all of them and calls the
    slot whose seat comes first
    ({!Llm_provider.Provider_admission.take_first_seat}). A resting slot's
    free seat does not end that wait: an account that refuses every
    request at once keeps its seat free. The slots with seats ahead of a
    slot called with a seat are passed as [Seats_full] and not called in
    this walk. A refused slot passes none: the busy slots ahead of it were
    asked nothing, stay in the walk, and a later step waits for their
    seats. Kind plays no part.

    {b Visit.} The seat goes to [visit] and is returned when the visit
    ends: answered, failed, stopped or raised. A visit may hand the seat on
    to a flow that returns it earlier; a seat returned twice is returned
    once. Before the walk calls a slot after a failed one,
    [on_advance ~failed ~next] records the move with the last failure and
    the slot about to be called, while that slot's seat is held. An
    [Error] ends the walk as [Stopped] at [next].

    {b Passes.} [on_pass] hears of each slot the walk passes when it
    passes it, in the order of [passed]: a held slot when a step's order
    sets it aside; a full slot while the seat of the slot called in its
    place is held, before [on_advance] and the visit; a failed slot after
    its visit. A raise in [on_pass] for a full slot returns that seat. A
    lane records its run there.

    Cancellation propagates, and a seat the walk holds is returned. *)
val walk
  :  now:(unit -> float)
  -> quota_scope_of:('slot -> Runtime_quota_window.scope option)
  -> candidate_backpressure_of:('slot -> Runtime_candidate_backpressure.candidate option)
  -> seats:('slot -> seats)
  -> visit:
       ('slot
        -> Llm_provider.Provider_admission.seat option
        -> ('value, 'failure, 'stop) visit_end)
  -> on_advance:(failed:'failure -> next:'slot -> (unit, 'stop) result)
  -> on_pass:(('slot, 'failure) passed -> unit)
  -> rests:('failure -> bool)
  -> 'slot list
  -> ('slot, 'value, 'failure, 'stop) walk_result
