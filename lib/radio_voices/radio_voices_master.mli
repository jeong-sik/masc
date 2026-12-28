(** From what a service gives to a recording that the station plays. *)

(** What comes around the words. *)
type timing = Radio_voices_laws.timing =
  | Normal
  | Question  (** The answer follows soon. *)
  | Reply
  | Backchannel  (** Heard under somebody else's words, and quieter. *)
  | Pickup  (** Follows at once on what was said before. *)
  | Closing

val filter : timing -> string
(** For ffmpeg. It is a part of a recording's name as well. *)

type sound = Mp3 of string | Wav of string | Aiff of string

(** When ffmpeg cannot read the sound. *)
type care =
  | Refuse  (** Also when only a part is broken. *)
  | Convert  (** The sound is of no use as it is. *)
  | Play_as_it_is

val in_a_folder : (string -> ('a, string) result) -> ('a, string) result
(** For files that a program writes. Only this user can look into the folder, and
    it is gone when the function is done or cancelled. *)

val make :
  Eio_unix.Stdenv.base -> ffmpeg:string option -> seconds:float -> timing -> care -> sound -> (string, string) result
(** An MP3 file of 44.1 kHz and 128 kbit/s. Without ffmpeg an MP3 file stays as it
    is, and anything that needs ffmpeg is an [Error]. *)
