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

val from_substring : string -> off:int -> len:int -> Yojson.Safe.t
(** [from_substring s ~off ~len] reads one complete value, as
    [Yojson.Safe.from_string (String.sub s off len)] does. Error locations
    refer to this slice. No part of the input is retained. *)

val from_string : string -> Yojson.Safe.t
(** Read one complete value with the defaults of [Yojson.Safe.from_string]. *)
