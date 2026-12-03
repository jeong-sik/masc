(** Splits a [text/event-stream] body into events as bytes arrive.

    It follows the WHATWG event-stream rules: a line ends at CRLF, LF or CR;
    a blank line ends an event; a line starting with [:] is a comment; an
    event with no [data] line is not sent; one UTF-8 byte order mark at the
    start is skipped. [retry] is read and ignored, because the resume rules
    decide when to connect again. One parser reads one body: an event the
    body ends inside stays in the parser, so the next body needs a new
    parser. A port of apps/apple/MascClient/Sources/ServerSentEvents.swift. *)

type event = {
  name : string option;  (** The [event] field, when the event had one. *)
  data : string;  (** The [data] lines joined with LF, as bytes. *)
  id : string option;
      (** The [id] field of this event, when it had one. It does not carry
          over to the next event as the browser's last event ID does: a
          Keeper chat response sends its opening RUN_STARTED and its closing
          frames without an id, and those have no journal position. *)
}

type t

val create : unit -> t

val feed : t -> string -> event list
(** The events these bytes complete, in order. *)
