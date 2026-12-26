(** How the fleet scan grades the fleet, as it reports it in [status].

    The dashboard accepts exactly these three words. *)

type t =
  | Fleet_ok  (** Nothing the scan checks holds. *)
  | Fleet_degraded
      (** Keepers can still take turns, but something the scan checks holds:
          a turn configuration error, a session that needs recovery, turn
          capacity below target, a task owner without a fiber, or a backlog
          read that fell back. *)
  | Fleet_blocked
      (** No keeper can take a turn, or every target keeper waits on the
          operator. *)

val wire_name : t -> string

