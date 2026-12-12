(** Compact JSON for string-heavy request trees and versioned history.
    No mutable state is shared between calls. *)

val to_string : Yojson.Safe.t -> string
(** Same bytes and scalar encoding errors as [Yojson.Safe.to_string] with
    default options. Fields stay in occurrence order, including duplicates.
    Raw [Intlit] text is emitted verbatim. This does not validate input. *)
