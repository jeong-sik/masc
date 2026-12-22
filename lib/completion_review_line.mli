(** Which completion reviews wait for a review slot, and which one runs now.

    A wake asks for one look at a verification. At most one look is
    outstanding: a verification stands in line once, and a wake that comes
    while it runs is kept on that run and handed back when the run ends. A
    wake is therefore neither lost nor looked at twice. Nothing here is
    durable; the backlog holds the obligation and the boot sweep reads it. *)

module Key : sig
  type t =
    { task_id : string
    ; verification_id : string
    }

  val compare : t -> t -> int
end

type t

val create : unit -> t

val enter : t -> Key.t -> bool
(** A wake. [true]: the verification now stands in line, and the caller calls
    {!begin_turn} once it holds a slot. [false]: a look is outstanding already,
    in line or on the run this wake is now kept on. *)

val begin_turn : t -> Key.t -> bool
(** The turn of a verification that {!enter} put in line. [true]: it runs until
    {!finish}. [false]: {!claim} took its place in line. *)

val claim : t -> Key.t -> bool
(** Run on the verification without standing in line, until {!finish}. A place
    it holds in line becomes a wake kept on this run. [false]: it runs
    already. *)

val finish : t -> Key.t -> bool
(** The run is over. [true]: a wake was kept on it, and the caller asks for the
    look again. *)
