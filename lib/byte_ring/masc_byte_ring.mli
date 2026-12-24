(** A rolling byte suffix for a single writer. Callers serialize access. *)

type t

val create : ?capacity:int -> unit -> t
(** Reserve [capacity] bytes up front if the final size is known.
    Otherwise allocate as writes arrive. *)

val length : t -> int

val append : t -> limit:int -> bytes -> pos:int -> len:int -> unit
(** Copy a slice and retain only the newest [limit] bytes of the result.
    The limit may change on any append. Growth does not restore a dropped
    prefix. [limit] must be in [0 .. Sys.max_string_length]. *)

val keep_suffix : t -> max_bytes:int -> skip:(char -> bool) -> unit
(** Keep at most the last [max_bytes] bytes, skipping leading bytes matching
    [skip] even if the contents already fit. Leaves the capacity unchanged.
    Requires a nonnegative limit. *)

val blit : t -> bytes -> int -> unit
(** Copy the retained bytes in stream order at the given offset. *)

val contents : t -> string
(** An immutable snapshot, independent of later writes. *)

val clear : t -> release:bool -> unit
(** Drop the contents, optionally releasing the backing buffer too. *)
