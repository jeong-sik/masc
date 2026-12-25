(** Byte identity used by a Keeper read and by source-bound memory writes: the
    SHA-256 of the file, which a tool result, a tool argument and the stored
    fact write as ["sha256:"] and the digest. *)

val max_bytes : int
(** Maximum source size the current-memory store can bind and revalidate. *)

val digest_of_wire : string -> Agent_core_sha256.t option
val digest_to_wire : Agent_core_sha256.t -> string
