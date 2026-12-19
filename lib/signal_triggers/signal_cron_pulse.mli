(** The [cron_pulse] signal: [run_cron_pulse_watcher] of [bridge.py], with
    its clocks, its waiting and its delivery given by the caller. *)

type interval
(** Seconds between interval pulses. *)

val min_interval : float
(** 0.01, [MIN_CRON_INTERVAL_SEC]. The bridge command line refused
    [--interval-sec] below 1.0 before it got here; that floor belongs to
    the command line, not to this loop. *)

val interval : float -> interval option
(** [None] unless finite and at least {!min_interval}. *)

val seconds : interval -> float

type schedule =
  | Cron of Signal_cron.t
  | Every of interval
  | Cron_and_every of Signal_cron.t * interval  (** Both pulse, sharing one tick count. *)

type 'e effects = {
  stopped : unit -> bool;  (** [stop.is_set()]. *)
  monotonic : unit -> float;  (** Seconds that never go back. *)
  local_time : unit -> Signal_cron.Local_time.t;  (** The wall clock where the operator is. *)
  emit : (string * Yojson.Safe.t) list -> (unit, 'e) result;
      (** Delivers one [cron_pulse] signal's fields, without [trigger_kind]
          and [observed_at]. *)
  delivery_failed : 'e -> unit;
      (** Called with each [Error] from [emit]; the pulses go on. *)
  wait : float -> unit;  (** Sleeps that many seconds or until stopped. *)
}

val run : schedule -> 'e effects -> unit
(** Pulses until [stopped ()], reading the effects in the order Python
    called them. Each round:
    - when the interval's next pulse is due on {!effects.monotonic}, emits
      [mode: "interval"], [interval_sec] and [tick]. The next pulse is an
      interval later. When that is already past once the emit returns,
      the missed pulses are skipped, keeping the cadence.
    - for a cron schedule, emits [mode: "cron"], [expression] and [tick]
      once in each minute of {!effects.local_time} it matches. A minute
      shown twice when the clock goes back pulses twice.
    - waits until the next interval pulse, at least 0.01 and at most 0.25
      seconds; 0.25 without an interval.

    [tick] counts the pulses of both kinds from 1, delivered or not. A
    failed delivery goes to {!effects.delivery_failed} and the round goes
    on: Python's [emit] logged a failure and returned, so one refused
    delivery never stopped the pulses. *)
