(** The address of a voice server, as an endpoint of [voice] names it. *)

type t = private string
(** The text as written. *)

val of_string : string -> t option
(** [None] unless the text is an [http] or [https] address with a host and no
    user name. Plain [http] is taken, because a voice server on this computer
    or beside it speaks it. An address without a scheme is refused: the program
    that dials it would guess one, and the endpoint's key goes out with the
    request. The client dials the host and the port the text names
    ({!Url_text.read_as_written}). *)

val elevenlabs : t
(** Where ElevenLabs answers, for an endpoint of its kind that names no
    address. *)

val google_tts : t
(** Where Google Cloud Text-to-Speech answers, for an endpoint of its kind that
    names no address. *)

val uri : t -> Uri.t
(** The address as the HTTP client reads it. *)

val expected : string
(** What such an address is, for the message that refuses another text. That
    message does not repeat the text, which can hold a password. *)
