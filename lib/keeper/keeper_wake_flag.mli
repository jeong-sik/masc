(** A heartbeat flag of a Keeper's registry entry that its patchbay lamp
    reads: [fiber_wakeup] and [cycle_before_turn]
    ({!Patchbay_group_rosters.keeper_status}). Every write goes through this module.
    A write that changes the value tells each subscriber whose flag it was,
    so a lamp that moves with no other input is read again (RFC
    a-notice-names-the-read-that-changed §4.6, decision (가)). *)

type t

val create : base_path:string -> keeper:string -> t
(** A lowered flag of [keeper] in the workspace whose canonical base path is
    [base_path]. *)

val get : t -> bool

val set : t -> bool -> unit
(** Writes the value and tells the subscribers when it differs from the value
    before. *)

val take : t -> bool
(** Lowers a raised flag in one step. [true] when this call lowered it, and
    the subscribers are told; [false] when it was already lowered. *)

val subscribe : (base_path:string -> keeper:string -> unit) -> unit -> unit
(** The writer calls each subscriber on its own fiber, before the write
    returns: a subscriber must not block or yield. Returns the removal, which
    may be called more than once. *)

val failed_notifications : unit -> int
(** How many subscriber calls raised. A subscriber that raises neither undoes
    the write nor keeps the others from being told. *)
