(** Tones in 16-bit audio: the Goertzel detector of [detectors.py]
    ([pcm16_to_floats], [goertzel_power], [rms_dbfs], [FrequencyHit],
    [GoertzelFrequencyDetector]), its test tone [synthesize_dtmf_pcm16],
    and what [run_audio_frequency_watcher] of [bridge.py] did with a hit.
    Capturing audio stays with the caller.

    Floats are computed as Python computed them: the same operations in
    the same order, each product rounded before it is added (no fused
    multiply-add), and sums of squares with the compensated summation of
    CPython's [sum]. [sin], [cos] and [log10] come from the C library, as
    in Python, so on one machine the results are Python's bit for bit.
    Another C library may differ in their last bit. *)

(** {1 DTMF keys} *)

type key = One | Two | Three | A | Four | Five | Six | B | Seven | Eight | Nine | C | Star | Zero | Hash | D

val key_of_string : string -> key option
(** [0] to [9], [*], [#], and [A] to [D] in either case: what
    [digit.upper()] turned into a [DTMF_MAP] value. *)

val key_to_string : key -> string
(** [0] to [9], [*], [#], or [A] to [D]. *)

val frequencies : key -> float * float
(** The row and column tones in Hz: 697, 770, 852 or 941, and 1209, 1336,
    1477 or 1633. *)

val synthesize_dtmf : ?sample_rate:int -> ?duration:float -> ?amplitude:float -> key -> string option
(** [synthesize_dtmf_pcm16]: [int(sample_rate * duration)] samples
    (defaults 16,000 Hz and 0.1 s) of the two tones, each of [amplitude]
    (default 0.4) full scale, little-endian 16-bit, rounded half to even
    and clamped. [None] where Python raised: the count not finite or
    below 0, or a sample not finite. A count past
    [Sys.max_string_length / 2] is [None] too, where Python ran out of
    memory. *)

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
  | Unheard_target of float
      (** Not strictly between 0 and half the sample rate, or NaN: its
          power is always 0, so it never made a hit. *)
  | Unreachable_peak of float
      (** NaN, or above 0 dBFS, the level of full-scale samples: no frame
          reaches it. *)

val detector : ?target_hz:float -> ?dtmf:bool -> ?peak_db:float -> int -> (detector, detector_error) result
(** [GoertzelFrequencyDetector(sample_rate=..., target_hz=...,
    dtmf=..., peak_db=...)] with the thresholds the bridge left at their
    defaults: a tone needs -35 dBFS and an energy ratio of 0.25.

    Differs from Python on purpose: a target or a peak that can never make
    a hit is refused, and the detector's other parts with it. Python ran
    with it and never reported it. *)

val sample_rate : detector -> int

type hit =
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

val frame_bytes : detector -> int option
(** The bytes the watcher read as one frame: 100 ms of samples,
    [int(sample_rate * 0.1) * 2]. [None] below two samples, where the
    watcher refused to start. A stream that ended in the middle of a frame
    ended the watcher; that last part was not analyzed. *)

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
