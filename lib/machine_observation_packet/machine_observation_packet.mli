(** Retain full machine-live payloads as packet artifacts, leaving only digest
    references in model-visible row fields. No filesystem or host dependency. *)

(** A worker's screen as PNG file bytes. [of_png] reads the size from the
    PNG header and refuses bytes that are not a complete PNG file. *)
module Screen : sig
  type t = private { width : int; height : int; png : string }
  val of_png : string -> (t, string) result
end

(** The [screen] field of a retained [machine_live] payload:
    [{"format": "png", "width": w, "height": h, "png": {"uri": ..., "sha256": ...}}].
    The size and format stay in this JSON; [png] names the retained blob
    [lane-png:<sha256>], which holds only the PNG file (#49804). *)
module Screen_reference : sig
  type t = { width : int; height : int; uri : string; sha256 : Agent_core_sha256.t }
  val to_json : t -> Yojson.Safe.t
  val of_json : Yojson.Safe.t -> (t, string) result
  (** Exactly the four fields above, a positive size, a non-empty URI and a
      lowercase SHA-256. Any other shape is an error. *)
end

(** The 44-byte header of a mono 16-bit PCM WAV file, as
    [Dos_audio.wav_header] writes it. *)
module Wav : sig
  type t = private { rate : int; samples : int }
  val header_bytes : int
  val bytes_per_sample : int
  val read : string -> (t, string) result
  (** RIFF WAVE, one 16-byte PCM fmt chunk, mono, 16 bits, a positive rate
      with its byte rate, then a data chunk that holds the rest of the file in
      whole samples, with the RIFF and data sizes matching the file. Any other
      file is an error. *)
end

(** The sound one observation's moves made, from the samples a machine
    recorded since the previous observation. *)
module Sound : sig
  type range = {
    origin : int;  (** the machine's clock when recording began: a CPU cycle (DOS) or a
                       completed frame (MSX) *)
    first_sample : int;  (** the clip's first sample, counted from [origin] *)
    samples : int;
    rate : int;  (** samples a second *)
  }
  (** The next clip starts at [first_sample + samples]. A later start means
      the samples between were dropped. Another [origin] is a new recording,
      counted from sample 0 again. *)

  type t = private
    | Off  (** this machine records no sound *)
    | Silent of range  (** every sample is zero; no bytes travel *)
    | Clip of range * string  (** the WAV file of [range] *)

  val off : t

  val recorded : range -> wav:string -> (t, string) result
  (** [wav] is the WAV file of [range]: {!Wav.read} must find [range]'s rate
      and sample count. A file whose samples are all zero, or that has none, is
      [Silent range]. Anything else, or a negative position or count, is an
      error. *)
end

(** The [sound] field of a retained [machine_live] payload. Exactly one of
    [{"kind": "off"}],
    [{"kind": "silent", "origin", "first_sample", "samples", "rate"}] and
    [{"kind": "clip", "origin", "first_sample", "samples", "rate",
      "wav": {"uri": "lane-wav:<sha256>", "sha256": ...}}]. *)
module Sound_reference : sig
  type wav = { uri : string; sha256 : Agent_core_sha256.t }
  type t = Off | Silent of Sound.range | Clip of Sound.range * wav
  val to_json : t -> Yojson.Safe.t
  val of_json : Yojson.Safe.t -> (t, string) result
  (** Exactly the fields of one shape above, integers with a positive rate
      and no negative position or count, a clip of at least one sample whose
      [wav] names [lane-wav:] and a lowercase SHA-256. Any other shape is an
      error. *)
end

type encoded = private { packet : Yojson.Safe.t; live_bytes : int }

val encode_measured :
  screen:Screen.t option -> sound:Sound.t -> Yojson.Safe.t -> (encoded, string) result
(** Like [encode], with the exact size of the serialized [machine_live]
    before base64 encoding. This is measured while writing the artifact. *)

val encode :
  screen:Screen.t option -> sound:Sound.t -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** The packet's one row that carries [machine_live] gets the screen and the
    sound. [screen] becomes an [image/png] artifact declared as evidence of
    that row, and [machine_live.screen] its {!Screen_reference}. [sound]
    becomes [machine_live.sound], its {!Sound_reference}; a [Clip]'s WAV is an
    [audio/wav] artifact declared as evidence of the row. A packet without
    such a row, a second such row, or a [machine_live] that already has a
    [screen] or a [sound], is an error. *)
