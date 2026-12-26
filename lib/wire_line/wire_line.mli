(** The next line of a program that answers a line at a time.

    [Eio.Buf_read.line] looks at every byte in OCaml. A message of a client or an
    add-on worker is one line however long it is, and the domain that reads it
    does nothing else meanwhile. This looks for the end of the line with
    [memchr]. *)

type t
(** A line that still sits in its reader. *)

val next : Eio.Buf_read.t -> t
(** The line at the front of the reader, which waits for the rest of it as
    [Eio.Buf_read.line] does and ends the same way: a line feed, with or without
    a carriage return before it, or the end of the input.
    @raise End_of_file if the input has ended and nothing is left.
    @raise Eio.Buf_read.Buffer_limit_exceeded if the line outgrows the reader. *)

val text : t -> Cstruct.t
(** The line without its end. This is the reader's own memory: it holds the line
    until {!consume} or the next read, and until then any domain can read it. *)

val consume : Eio.Buf_read.t -> t -> unit
(** Takes the line and its end from the reader that gave it. *)

val line : Eio.Buf_read.t -> string
(** The next line, copied and consumed: [Eio.Buf_read.line]. *)
