(** Admission for new journal rows. Historical decoding and replay keep
    the timestamps of rows already on disk. *)

val valid : float -> bool
(** A fresh nonnegative timestamp that can be rendered in RFC 3339. *)

val clock : float -> (unit, string) result

val check
  :  prior:Keeper_memory_os_types.fact list
  -> at:float
  -> cause:Librarian_log.cause
  -> effects:Librarian_effects.t
  -> (unit, string) result
(** Every new value must pass {!valid}. A replacement may carry the exact
    observation selected from its predecessors in the held snapshot.
    An empty [prior] offers no evidence for historical timestamps. *)
