(** The request id of a new message: a lowercase UUID version 4, as the
    Swift app makes it. The server takes 1 to 128 bytes of
    [A-Za-z0-9_.-] (keeper_operation_id.ml), and this is 36 of them. *)

val of_random_bytes : string -> string
(** The id from 16 random bytes; [Invalid_argument] for another length. *)

val make : _ Eio.Flow.source -> string
(** The id from 16 bytes of [source], the system's secure random source
    ([Eio.Stdenv.secure_random]). *)
