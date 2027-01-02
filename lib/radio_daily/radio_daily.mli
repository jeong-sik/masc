(** Private production-desk export. This command has no station or network
    access. Its caller rechecks the edition before publishing it. *)

val protocol : Yojson.Safe.t
(** Required by the publisher even when the station runs in its own process. *)

val main : unit -> int
(** Read one complete document from stdin. On success write a header with
    the edition kind and both byte counts, then HTML and ZIP in order.
    A preview has no ZIP. On error write no document and return nonzero. *)
