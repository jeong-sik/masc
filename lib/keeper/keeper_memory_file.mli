(** Byte identity used by a Keeper read and by source-bound memory writes. *)
type digest = private string

val max_bytes : int
(** Maximum source size the current-memory store can bind and revalidate. *)

val digest_of_wire : string -> digest option
val digest : string -> digest
val digest_to_wire : digest -> string
