(** The [cron_pulse] signal. When it rings is decided by
    {!Signal_pulse_laws}, extracted from [proofs/signal_pulses]. The clocks,
    the waiting and the delivery are given by the caller. *)

type interval

val interval : float -> interval option
(** So many seconds between pulses: from 0.01 to a thousand million. *)

type schedule =
  | Cron of Signal_cron.t
  | Every of interval
  | Cron_and_every of Signal_cron.t * interval  (** Both pulse, sharing one tick count. *)

type 'e effects = {
  stopped : unit -> bool;
  monotonic : unit -> int;  (** Nanoseconds that never go back, from 0. *)
  local_time : unit -> Signal_cron.Local_time.t;
  emit : (string * Yojson.Safe.t) list -> (unit, 'e) result;
      (** Delivers one [cron_pulse] signal's fields, without [trigger_kind]
          and [observed_at]. *)
  delivery_failed : 'e -> unit;
  wait : int -> unit;  (** Sleeps that many nanoseconds or until stopped. *)
}

val run : schedule -> 'e effects -> unit
(** Pulses until [stopped ()]. A pulse has [mode] ([interval] or [cron]), what
    it was declared with ([interval_sec] or [expression]) and [tick], which
    counts the pulses from 1, delivered or not. A delivery that failed is
    reported, and the pulses go on. *)
