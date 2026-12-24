(** Values read from a connection by the decoders of {!Signal_triggers}. *)

val next : Eio.Buf_read.t -> (string -> int -> ('a, 'e) Signal_triggers.Read.t) -> ('a, 'e) result
(** Reads until the decoder has its value, and leaves what comes after it.
    Raises [End_of_file] when the connection ends first. *)
