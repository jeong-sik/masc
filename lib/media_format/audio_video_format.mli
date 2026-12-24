(** The audio and video formats a workspace attachment may hold and the
    terminal plays. *)

type t =
  | Mp3
  | Wav
  | Ogg
  | Midi
  | Mp4_audio
  | Webm_audio
  | Mp4_video
  | Webm_video
  | Quicktime

val wire_mime : t -> string
(** The IANA media type, e.g. ["video/mp4"]. *)

(** Content that need not be in memory as a whole. *)
type source =
  { length : int
  ; read : pos:int -> len:int -> string
    (** The [len] bytes from [pos]. Nothing past [length] is asked for. *)
  }

val of_source : source -> t option
(** The format the content starts as. Whether an MP4 has a picture is in its
    movie header, which can lie anywhere in the file, so a piece of an MP4 can
    read as {!Mp4_audio}. *)

val of_bytes : string -> t option
(** {!of_source} of content that is in memory. *)
