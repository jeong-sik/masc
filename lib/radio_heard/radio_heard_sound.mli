(** What two other programs do with a recording. Each reads it from a file that
    lost its name before the first byte was written, so nothing of the sound is
    left on the disk, however this program ends. *)

val cut :
  Eio_unix.Stdenv.base -> folder:string -> ffmpeg:string -> minutes:int -> string -> (string, string) result
(** The first minutes of a recording, or of the beginning of one, as a small MP3
    file. [ffmpeg] can open nothing but the recording: a playlist in it leads
    nowhere. *)

type masc = { program : string; base_path : string; port : int option }

val transcribe :
  Eio_unix.Stdenv.base ->
  folder:string ->
  masc:masc ->
  Voice_transcription_hints.t ->
  string ->
  (string, Voice_transcription_exit.t * string) result
(** What [masc voice-transcribe] writes down of a recording. [Error] says
    whether the recording may have left this computer, and why there is no
    transcript. *)
