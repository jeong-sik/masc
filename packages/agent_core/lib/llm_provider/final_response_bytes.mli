(** A connection's bytes from its final response on.

    A server may send interim 1xx responses before the final one, and a client
    has to read past them (RFC 9110 §15.2). cohttp-eio hands back the first
    response head it reads and drops the buffer the rest arrived in, so the
    final response cannot be read after it. The interim heads are taken off
    here, below cohttp-eio. cohttp's own response reader parses each head. A
    1xx head ends at its header section and carries no content, so it is
    dropped whole, and everything from the first other head on is passed up
    unchanged. 101 (Switching Protocols) is the last HTTP message on its
    connection, so it is passed up as the answer.

    The reader buffers ahead of the head it parses. Every byte it pulled is
    kept, so the bytes from the final head on are passed up before the
    connection is read again. *)

type t

(** [create read] filters the bytes [read] fills a buffer with. [read] answers
    how many it wrote and raises [End_of_file] at the end. *)
val create : (Cstruct.t -> int) -> t

(** Fill the buffer with the next bytes and answer how many. Raises what [read]
    raises, {!Http_error.Response_head_too_large} and
    {!Http_error.Too_many_interim_responses}. *)
val single_read : t -> Cstruct.t -> int
