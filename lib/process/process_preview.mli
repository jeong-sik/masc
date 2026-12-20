(** Bounded foreground stream previews for both process backends. *)

val create : unit -> Exec_buffer.t
val chunk_size : int

type t = Untruncated_stdout of string | Truncated_stdout of string

val of_buffer : Exec_buffer.t -> t
val text : t -> string
