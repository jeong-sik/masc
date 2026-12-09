type t =
  | Ok
  | Idle
  | Warming
  | Snapshot_not_ready
  | Degraded
  | Stale
  | Warning
  | Unavailable
  | Unknown
  | Blocked
  | Error
  | Timeout
  | Unrecognized of string
      (** A word this vocabulary never declared, kept verbatim. Distinct
          from the explicit ["unknown"] ([Unknown]): an undeclared word may
          be a grade worse than anything declared, so it ranks with the
          worst rung instead of folding into [Unknown]. *)

val of_string_opt : string -> t option
(** [None] when the word is not in this vocabulary. Use this wherever the
    difference between an explicit ["unknown"] and a word nobody declared
    changes what happens. *)

val of_string : string -> t
(** Total form of {!of_string_opt} for callers that only render a status.
    An undeclared word becomes [Unrecognized] carrying the word itself --
    never [Unknown], which is reserved for the explicit ["unknown"]. *)
val to_string : t -> string
val equal : t -> t -> bool
val pp : Format.formatter -> t -> unit
val rank : t -> int
val max : t -> t -> t
val max_string : string -> string -> string
val requires_operator_action : t -> bool
