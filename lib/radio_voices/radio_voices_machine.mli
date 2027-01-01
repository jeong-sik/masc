(** Voices of programs on this machine. Each gets the words from a file and never
    among its arguments, which others on the machine can see. *)

type masc = { program : string; workspace : string; port : int }

val masc :
  Eio_unix.Stdenv.base -> masc -> speaker:string -> string -> (string, Radio_voices_health.issue * string) result
(** The voice that MASC has for this speaker, as an MP3 file. A refusal from
    its provider is separate from the station's own ElevenLabs credential.
    Keep only the CLI's known reason codes for the operator. *)

(** A model that runs in Python, with addons/radio/say_live.py. *)
type preset = { python : string; script : string; model : string }

val style : string -> (string, string) result
(** The preset voice of a speaker without one. A speaker always gets the same. *)

val preset :
  Eio_unix.Stdenv.base -> preset -> seconds:float -> threads:int option -> style:string -> language:string -> string ->
  (string, string) result
(** A WAV file. *)

val system_voice : string -> language:string -> string option
(** From what [say -v ?] lists, the voice for this language. One for another country
    will do. *)

val system : Eio_unix.Stdenv.base -> say:string -> language:string -> string -> (string, string) result
(** An AIFF file from macOS. *)
