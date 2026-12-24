(** The last value whose notice went out, so a producer that builds a value
    again announces only when the new value differs from it (RFC
    a-notice-names-the-read-that-changed §3.7). The value is derived and lives
    in memory: a new [t] is empty, so its first offer announces. *)

type 'a t

val create : equal:('a -> 'a -> bool) -> unit -> 'a t

type outcome =
  | Announced
      (** The value differs and its notice went out; it is the last value now. *)
  | Unchanged  (** The value equals the last one; nothing is sent. *)
  | Not_sent of exn
      (** The value differs and [announce] failed. A reader may read the value
          all the same, so there is no last value now: the next offer
          announces, whatever its value. *)

val offer : 'a t -> 'a -> announce:(unit -> (unit, exn) result) -> outcome
(** Calls [announce] when the value differs from the last one. The last value
    is cleared first: if [announce] raises or fails, the next offer announces.
    One fiber offers to a [t]: two offers that meet inside [announce] may both
    send. *)
