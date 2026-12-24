(** Lookups in string-keyed lists where repeating a key is significant. *)

type 'a occurrence = Missing | One of 'a | Duplicate

val find : string -> (string * 'a) list -> 'a occurrence
(** Match exact keys. Even equal values at two positions count as duplicates. *)

val unique : string -> (string * 'a) list -> 'a option
(** Use when both a missing field and a repeated field invalidate the value. *)

val observe : 'a occurrence -> 'a -> 'a occurrence
(** Add one occurrence of an already matched key. Suitable for collecting
    several fields in one pass. Once a duplicate, always a duplicate. *)
