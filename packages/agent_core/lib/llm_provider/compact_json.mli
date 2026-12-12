(** Compact JSON for string-heavy request trees and versioned history.
    No mutable state is shared between calls. *)

val to_string : Yojson.Safe.t -> string
(** Same bytes and scalar encoding errors as [Yojson.Safe.to_string] with
    default options. Fields stay in occurrence order, including duplicates.
    Raw [Intlit] text is emitted verbatim. This does not validate input. *)

val byte_length : Yojson.Safe.t -> int
(** [String.length (to_string json)] without copying long string values
    into the output buffer. Scalar formatting and errors use the same writer.
    The count is in bytes, including quotes and escapes. *)
