(** Stall detection for the GTK main loop (RFC-native-keeper-chat-clients
    D6 rule 3): a timer in the main loop beats, and a fiber in the Eio
    domain writes a line when the beats stop for longer than the limit. The
    spike saw two stalls of 30 s or more in 62 runs, under a stalled Docker
    VM; this records the next one with its length. Times are monotonic
    (Mtime_clock), so a suspend or a clock step is not taken for a stall.

    The beat itself wakes the main loop. A main loop written by hand without
    [Glib.Main.wrap_poll_func] (D6 rule 1) then no longer hangs the worker:
    each wake lets it go on, so that mistake shows as worker delays of up to
    one beat, not as a stall here. The bridge check outside the app runs
    without a beat to catch it. *)

type t

val beat_interval_ms : int
(** 250 ms between beats: four wakes a second for an idle window. *)

val default_limit_ms : int
(** 2 s without a beat is a stall: eight missed beats. *)

val create : now:Mtime.t -> limit_ms:int -> t

val beat : t -> now:Mtime.t -> unit
(** Called from the GTK main loop's timer. *)

val stop : t -> unit
(** The window is closing: its beats end, and that is not a stall. *)

type reading =
  | Running
  | Stalled of float  (** Seconds since the last beat, past the limit. *)
  | Recovered of float  (** A stall ended; it lasted at least these seconds. *)

val check : t -> now:Mtime.t -> reading
(** One look. [Stalled] comes once per stall, then [Running] until a beat
    ends it with [Recovered]; always [Running] once stopped. *)

val watch : t -> _ Eio.Time.clock -> on_reading:(reading -> unit) -> 'a
(** Looks every half limit forever, at [Mtime_clock.now]; [on_reading] gets
    each [Stalled] and [Recovered]. *)
