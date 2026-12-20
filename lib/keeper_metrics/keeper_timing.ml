(** Keeper_timing — deterministic timing helpers for turn cycle telemetry. *)

(** Round to 1 decimal place for compact JSON output. *)
let round1 (v : float) : float =
  Float.round (v *. 10.0) /. 10.0

type timer = Monotonic_deadline.stopwatch

let start = Monotonic_deadline.start
let elapsed_ms = Monotonic_deadline.elapsed_ms

let integer_ms elapsed_ms =
  if not (Float.is_finite elapsed_ms) || elapsed_ms <= 0. then 0
  else if elapsed_ms >= float_of_int max_int then max_int
  else max 1 (int_of_float elapsed_ms)
;;

let elapsed_duration_ms timer = integer_ms (elapsed_ms timer)
