(** Tones in 16-bit audio: a Goertzel detector, and the signal of a hit.
    Capturing audio stays with the caller.

    Each product is rounded before it is added (no fused multiply-add), and
    squares are added with compensation, so every kind of processor gives the
    same results. [sin], [cos] and [log10] come from the C library: another one
    may differ in their last bit. *)

(** {1 DTMF keys} *)

(** The pad: a row per row tone (697, 770, 852 and 941 Hz) and a column per
    column tone (1209, 1336, 1477 and 1633 Hz). *)
type key = One | Two | Three | A | Four | Five | Six | B | Seven | Eight | Nine | C | Star | Zero | Hash | D

val key_to_string : key -> string
(** [0] to [9], [*], [#], or [A] to [D]. *)

(** {1 The detector's arithmetic} *)

val samples : string -> float array
(** Signed little-endian 16-bit samples over 32,768. An odd last byte is
    ignored. *)

val goertzel_power : float array -> sample_rate:int -> float -> float
(** The power at that frequency over the squared sample count; 0 for fewer than
    two samples, a rate that is not positive, or a frequency not strictly
    between 0 and half the rate. A power below 0 or NaN is 0. *)

val mean_square : float array -> float
(** The mean of the squared samples: the energy a tone's power is compared with.
    0 for no samples. *)

val rms_dbfs : float array -> float
(** The level in dB full scale, [10 * log10] of the mean square; -120 for no
    samples or a mean square at most [1e-12]. *)

(** {1 The detector} *)

type detector

type detector_error =
  | Bad_sample_rate of int  (** Not positive. *)
  | Rate_below_a_frame of int
      (** Below 20 Hz: 100 ms holds fewer than two samples. *)
  | Nothing_to_detect  (** No DTMF, no target and no peak. *)
  | Unheard_dtmf of int
      (** A rate of 3,266 Hz or less: 1633 Hz, the column of keys A to D, is not
          below half the rate, so the samples cannot hold it. A to D would be
          lost, or read as another key of their row. *)
  | Unheard_target of float
      (** Not strictly between 0 and half the sample rate, or NaN: its power is
          always 0, so it never makes a hit. *)
  | Unreachable_peak of float
      (** NaN, or above 0 dBFS, the level of full-scale samples: no frame
          reaches it. *)

val detector : ?target_hz:float -> ?dtmf:bool -> ?peak_db:float -> int -> (detector, detector_error) result
(** A detector for audio of this sample rate. A tone needs -35 dBFS and an
    energy ratio of 0.25. The reasons are checked in the order {!detector_error}
    lists them; one part that can never make a hit refuses the others with
    it. *)

(* Only {!analyze} makes one: its numbers are finite. *)
type hit = private
  | Dtmf of { rms_db : float; energy_ratio : float; key : key }
  | Frequency of { rms_db : float; target_hz : float; energy_ratio : float }
  | Peak of { rms_db : float }

val analyze : detector -> string -> hit option
(** What one frame of 16-bit audio holds ([Signal_tone_laws.hear], on the
    powers measured here): a key, whose row and column tones are each more
    than three times as strong as any other of their group and make up a
    quarter of the sound; else the target, when it makes up a quarter of the
    sound; both only from -35 dBFS; else a peak, when the sound is at that
    level or above.

    The caller cuts the stream into frames of {!frame_bytes} bytes. *)

val signal : hit -> Signal_kind.t * (string * Yojson.Safe.t) list
(** The [audio_freq] signal for a hit, without [trigger_kind] and [observed_at]:
    [mode] ([dtmf], [frequency] or [peak]), [rms_db] to 2 places, then
    [frequency_hz] to 2 places, [energy_ratio] to 4 places and [dtmf_digit],
    where the hit has them. *)

(** {1 Frames and hits} *)

val frame_bytes : detector -> int
(** The bytes of one frame: 100 ms of samples, at least two samples. *)

type told
(** When a hit was last told. A value; {!tell} gives the next one. *)

val none_told : told

val tell : told -> now:int -> bool * told
(** Whether a hit at [now], nanoseconds on a clock that does not go back, is
    told: the first one, and one that comes 1.5 seconds or more after the last
    one told ([Signal_tone_laws.tell]). *)
