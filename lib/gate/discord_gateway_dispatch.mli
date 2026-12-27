(** The queue between the fiber that drives the Discord socket and the one that
    runs the caller's callbacks. A callback may wait for storage; the socket and
    its heartbeat may not. *)

type 'a t

val create : capacity:int -> 'a t
(** Holds up to [capacity] batches. *)

val try_add : 'a t -> 'a list -> bool
(** Admits a batch whole, or answers [false] when the queue is full. It never
    waits. Only one fiber may add. *)

val stop : 'a t -> unit
(** Ends {!run} after the batches already admitted. *)

val drained : 'a t -> unit Eio.Promise.t
(** Resolved once every batch admitted so far has been delivered. *)

val run : 'a t -> ('a -> unit) -> unit
(** Delivers in the order of admission until {!stop}. An exception of the callback
    ends it. *)
