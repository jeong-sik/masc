(** Tones in 16-bit audio: the Goertzel detector of [detectors.py]
    ([pcm16_to_floats], [goertzel_power], [rms_dbfs], [FrequencyHit],
    [GoertzelFrequencyDetector]) and what [run_audio_frequency_watcher]
    of [bridge.py] did with a hit. Capturing audio stays with the caller.

    Floats are computed as Python computed them: the same operations in
    the same order, each product rounded before it is added (no fused
    multiply-add), and sums of squares with the compensated summation of
    CPython's [sum]. [sin], [cos] and [log10] come from the C library, as
    in Python, so on one machine the results are Python's bit for bit.
    Another C library may differ in their last bit. *)

(** {1 DTMF keys} *)

(** The pad of [DTMF_MAP]: a row per row tone (697, 770, 852 and 941 Hz)
    and a column per column tone (1209, 1336, 1477 and 1633 Hz). *)
type key = One | Two | Three | A | Four | Five | Six | B | Seven | Eight | Nine | C | Star | Zero | Hash | D

val key_to_string : key -> string
(** [0] to [9], [*], [#], or [A] to [D]. *)

(** {1 The detector's arithmetic} *)

val samples : string -> float array
(** [pcm16_to_floats]: signed little-endian 16-bit samples over 32,768. An
    odd last byte is ignored. *)

val goertzel_power : float array -> sample_rate:int -> float -> float
(** [goertzel_power(samples, sample_rate, target_hz)]: the power at that
    frequency over the squared sample count; 0 for fewer than two samples,
    a rate that is not positive, or a frequency not strictly between 0 and
    half the rate. A power below 0 or NaN is 0, as Python's
    [max(0.0, power)] made it. *)

val mean_square : float array -> float
(** [sum(s * s for s in samples) / len(samples)]: the energy a tone's
    power is compared with. 0 for no samples, where Python divided by
    zero; {!analyze} never asks for it then. *)

val rms_dbfs : float array -> float
(** [rms_dbfs]: the level in dB full scale, [10 * log10] of the mean
    square; -120 for no samples or a mean square at most [1e-12]. *)

(** {1 The detector} *)

type detector

type detector_error =
  | Bad_sample_rate of int  (** Not positive, as Python refused. *)
  | Rate_below_a_frame of int
      (** Below 20 Hz: 100 ms holds fewer than two samples, and the
          watcher refused to start. *)
  | Nothing_to_detect  (** No DTMF, no target and no peak. *)
  | Unheard_dtmf of int
      (** A rate of 3,266 Hz or less: 1633 Hz, the column of keys A to D,
          is not below half the rate, so the samples cannot hold it. A to
          D are lost, or read as 2, 5, 8 or 0. Python ran such a detector;
          above 2,954 Hz its other twelve keys worked. *)
  | Unheard_target of float
      (** Not strictly between 0 and half the sample rate, or NaN: its
          power is always 0, so it never made a hit. *)
  | Unreachable_peak of float
      (** NaN, or above 0 dBFS, the level of full-scale samples: no frame
          reaches it. *)

val detector : ?target_hz:float -> ?dtmf:bool -> ?peak_db:float -> int -> (detector, detector_error) result
(** [GoertzelFrequencyDetector(sample_rate=..., target_hz=...,
    dtmf=..., peak_db=...)] with the thresholds the bridge left at their
    defaults: a tone needs -35 dBFS and an energy ratio of 0.25. The
    reasons are checked in the order {!detector_error} lists them.

    Differs from Python on purpose: a detector with nothing to detect, a
    target or peak that can never make a hit, or DTMF that cannot hear
    every key is refused, and its other parts with it. Python ran with it
    and never reported it. *)

(* Only {!analyze} makes one: its numbers are finite. *)
type hit = private
  | Dtmf of { rms_db : float; energy_ratio : float; key : key }
  | Frequency of { rms_db : float; target_hz : float; energy_ratio : float }
  | Peak of { rms_db : float }

val analyze : detector -> string -> hit option
(** [analyze_pcm16] on one frame of 16-bit audio, the first of these
    that holds:
    - with DTMF on and the frame at -35 dBFS or more: the strongest row
      and column tone (the first on a tie) when both have power, twice
      their sum over the mean square is at least 0.25, and each is more
      than three times the second strongest of its group;
    - with a target and the frame at -35 dBFS or more: twice the target's
      power over the mean square at least 0.25;
    - with a peak, the frame's level at the peak or above.

    The watcher passed frames of {!frame_bytes} bytes; the caller cuts the
    stream the same way. *)

val hit_fields : hit -> (string * Yojson.Safe.t) list
(** [FrequencyHit.to_payload()] without [trigger_kind]: [mode] ([dtmf],
    [frequency] or [peak]), [rms_db] to 2 places, then [frequency_hz] to
    2 places, [energy_ratio] to 4 places and [dtmf_digit], where the hit
    has them. Places are rounded as Python's [round(x, n)]. *)

val signal : hit -> Signal_kind.t * (string * Yojson.Safe.t) list
(** The [audio_freq] signal for a hit, without [trigger_kind] and
    [observed_at]. *)

(** {1 The watcher} *)

val frame_bytes : detector -> int
(** The bytes the watcher read as one frame: 100 ms of samples,
    [int(sample_rate * 0.1) * 2], at least two samples. A stream that
    ended in the middle of a frame ended the watcher; that last part was
    not analyzed. *)

type cooldown
(** When the watcher last reported a hit. A value; {!admit} gives the next
    one. *)

val cooldown : cooldown
(** No hit reported yet: the watcher's [last_emit = 0.0]. *)

val cooldown_seconds : float
(** 1.5. *)

val admit : cooldown -> now:float -> cooldown * bool
(** Whether a hit at [now] (wall-clock seconds, as [time.time()]) is
    reported: {!cooldown_seconds} or more after the last reported hit. A
    hit that is not reported does not restart the cooldown. *)
