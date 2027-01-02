(** One audience shared by the receiver, operator and hourly sampler. *)

type t

val create :
  Radio_store_database.t -> config:(unit -> Radio_station.Config.t) ->
  now:(unit -> float) -> t
(** [config] is the current effective station. It must not block. *)

val current : t -> Radio_store_audience.t
(** Read inside the operator's station snapshot for a consistent view
    of current receivers and their accumulated time. *)

val discard : t -> unit
(** Clear transient receivers and sampling readiness when a settings
    reload disables counting between reports. Keep the hourly totals. *)

val interrupt_sampling : t -> unit
(** Stop saving counts until the next reporting window is complete.
    Retain the last accepted report per receiver and the hourly totals. *)

type outcome = Off | Bad_report of string | Full | Recorded

val report :
  t -> channel:(Radio_station.Config.t -> string -> (string, string) result) ->
  Yojson.Safe.t -> (outcome, string) result
(** Call outside a transaction. Disabled counting discards all receivers.
    Storage errors retain the last successful report for each receiver. *)

val sample : t -> (int, string) result
(** One step of [run] for a host that schedules its own sampling. Call
    outside a transaction, with only one scheduler per tally. Returns the
    next interval in seconds, including during warm-up and while disabled. *)

val run : t -> mono:_ Eio.Time.Mono.t -> warn:(string -> unit) -> (unit, string) result
(** Run one sampler until cancelled. Report a failed write, skip
    that observation and check again after the minimum period. *)
