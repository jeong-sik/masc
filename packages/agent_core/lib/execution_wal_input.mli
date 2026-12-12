(** Positional reads from a bounded prefix of an execution journal.
    The caller owns the file. Reading never advances its cursor. *)

type t

val create : _ Eio.File.ro -> limit:int64 -> t

(** A single-fiber scan of a committed prefix. Read-ahead is limited to
    [Sys.io_buffer_size] and never crosses [limit]. The caller must discard
    the reader at the end of this scan. *)
val for_scan : _ Eio.File.ro -> limit:int64 -> t

val limit : t -> int64

(** Copy the unread part of the current scan window from [offset].
    No file access. Empty if [offset] is outside the buffered bytes.
    A cancelled caller can release its file while a worker holds this string. *)
val buffered_suffix : t -> offset:int64 -> string

(** Read exactly the requested bytes. Requests outside the prefix are invalid. *)
val read : t -> offset:int64 -> int -> string

(** Hash a file slice without allocating a string of the claimed size.
    A scan may consume an already buffered prefix of a large frame.
    The decoder independently rereads and checks the complete payload
    before returning it. *)
val sha256 : t -> offset:int64 -> length:int64 -> string
