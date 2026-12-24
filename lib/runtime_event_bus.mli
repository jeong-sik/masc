(** MASC runtime boundary for [Agent_core.Event_bus].

    This module owns the subscriber queue contract used by keeper/runtime code
    and yields before non-blocking drains so polling loops cannot starve other
    Eio fibers. *)

type handle

val subscribe
  :  capacity:int
  -> overflow:Agent_core.Event_bus.overflow
  -> purpose:string
  -> ?filter:Agent_core.Event_bus.filter
  -> Agent_core.Event_bus.t
  -> handle
(** Subscribe with a subscriber-owned queue contract. Invalid capacities fail
    explicitly before the subscription is installed. *)

val drain : handle -> Agent_core.Event_bus.event list

(** Events the subscription's overflow policy discarded since the previous
    {!drain_reporting_drops} on the same handle. *)
type overflow_loss =
  | Nothing_dropped
  | Dropped of int
  (** This many events passed the subscription's filter and were discarded
      before this drain returned. Which events they were is not known. *)

type batch =
  { events : Agent_core.Event_bus.event list
  ; overflow_loss : overflow_loss
  }

val drain_reporting_drops : handle -> batch
(** [drain], plus whether events were lost to the overflow policy. The drop
    counter is read after the drain, so every drop it reports belongs to an
    event published before this call returned, and a consumer that reacts to
    [Dropped] after this call covers it. The last reported count lives in the
    handle and is claimed with a compare-and-set, so concurrent drains of one
    handle split the drops between them and no drop is reported twice. *)

type awaited_batch =
  | Batch of batch
  | Unsubscribed

val await_reporting_drops : handle -> awaited_batch
(** Wait without polling for a non-empty batch or subscription cancellation.
    Claims overflow losses like {!drain_reporting_drops}. Fiber cancellation
    propagates and does not leave the subscription locked. *)

val await_available : handle -> Agent_core.Event_bus.availability
(** Wait without polling until the queue has an event or the subscription is
    closed. Takes nothing from the queue. *)

(** Stop delivery under the publisher lock, return the last FIFO batch
    and claim outstanding losses. Call under cancellation protection
    through the point where the batch is committed to the consumer. *)
val unsubscribe_and_drain_reporting_drops : Agent_core.Event_bus.t -> handle -> batch

val unsubscribe : Agent_core.Event_bus.t -> handle -> unit
val publish : Agent_core.Event_bus.t -> Agent_core.Event_bus.event -> unit
