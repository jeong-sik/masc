(** Keeper_timing — deterministic timing helpers for turn cycle telemetry. *)

(** Round to 1 decimal place for compact JSON output. *)
val round1 : float -> float

type timer

val start : unit -> timer
val elapsed_ms : timer -> float
(** A monotonic interval since {!start}, in milliseconds. *)

val integer_ms : float -> int
(** Project milliseconds onto integer telemetry. Positive finite durations
    occupy at least one millisecond and saturate at [max_int]. Non-positive
    or non-finite values have no positive interval to report and map to 0. *)

val elapsed_duration_ms : timer -> int
(** Read a timer and apply {!integer_ms}. *)
