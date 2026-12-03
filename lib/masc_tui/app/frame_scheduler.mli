(** Pure monotonic frame-pacing state machine and rolling frame telemetry.

    Presents a local Work Task selection at the end of the current input batch.
    Other interactive updates run at 60 FPS and animations at 30 FPS.
    The scheduler skips frames while {!Masc_tui_term.Terminal_out.behind} holds
    and sleeps without a frame timer when the UI is idle. *)

type pace =
  | Pace_interactive
      (** 60 FPS (~16.67 ms): typing, scrolling, resize, active chat stream. *)
  | Pace_animation
      (** 30 FPS (~33.33 ms): passive SSE updates, indicators, subtle transitions. *)

val frame_interval_60fps_ns : int64
(** [16_666_667L] ns (~16.67 ms). *)

val frame_interval_30fps_ns : int64
(** [33_333_333L] ns (~33.33 ms). *)

val backpressure_retry_ns : int64
(** [8_000_000L] ns (8 ms) retry delay when stdout output is backed up. *)

val interval_ns : pace -> int64

type decision =
  | Render_now
  | Skip_backpressure of { retry_at_ns : int64 }
  | Wait_until of { deadline_ns : int64 }
  | Sleep_idle

type next_deadline =
  | Next_deadline_ns of int64 option
      (** [Next_deadline_ns None] means pure 0 Hz sleep until {!Wake_bell}
          rings. *)

type telemetry = {
  frames_rendered : int;
  frames_skipped_backpressure : int;
  last_render_us : int;
  last_diff_us : int;
  last_dirty_cells : int;
  last_bytes_emitted : int;
  avg_render_us : int;
  avg_diff_us : int;
  max_render_us : int;
  window_samples : int;
}

type t

val create : ?window_capacity:int -> unit -> t
(** Create a fresh scheduler marked dirty for the initial boot frame.
    [window_capacity] bounds the rolling telemetry window (default [60]). *)

val mark_dirty : ?pace:pace -> t -> t
(** Mark the framebuffer dirty. Defaults to {!Pace_interactive}. The fastest
    pending pace applies to the current frame. *)

val mark_observation : t -> t
(** Mark a settled observation for display. An empty background diff leaves
    this update paced by the last actual output. An observation that also
    emits nothing restores ordinary pacing until the screen changes. *)

val set_extra_deadline : int64 option -> t -> t
(** Register an optional future monotonic wakeup (e.g. toast expiry or active
    voice recording timer). Pass [None] when idle so {!next_deadline} returns
    [Next_deadline_ns None]. *)

val is_dirty : t -> bool
val current_pace : t -> pace

val decide : ?input_ready:(unit -> bool) -> now_ns:int64 -> output_behind:bool -> t -> decision
(** Pure scheduling decision at monotonic timestamp [now_ns] given whether the
    non-blocking terminal writer currently has queued bytes. [input_ready]
    is consulted only if a dirty frame with a ready writer would otherwise wait. *)

val record_rendered :
  now_ns:int64 ->
  render_us:int ->
  diff_us:int ->
  dirty_cells:int ->
  bytes_emitted:int ->
  t ->
  t
(** Clear the dirty bit and record the render and diff costs. Any terminal
    output, including a cursor change, paces subsequent frames. *)

val record_skipped_backpressure : now_ns:int64 -> t -> t
(** Record a frame skipped due to stdout backpressure while keeping the dirty
    flag armed for the retry slot. *)

val next_deadline : ?input_ready:(unit -> bool) -> now_ns:int64 -> output_behind:bool -> t -> next_deadline
(** Next monotonic wakeup instant, or [Next_deadline_ns None] for pure 0 Hz
    idle sleep until {!Wake_bell} rings. *)

val telemetry : t -> telemetry
