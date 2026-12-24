(** Byte offsets at UTF-8 boundaries. These operations do not validate or
    rewrite the input. Callers decide how to display malformed sequences. *)

val is_continuation : char -> bool
(** Whether a byte has the UTF-8 continuation prefix [10]. *)

val at_or_before : string -> int -> int
(** Clamp the offset to the string and move left past continuation bytes,
    stopping at the first byte of the string if no lead is found. *)

val at_or_after : string -> int -> int
(** Clamp the offset to the string and skip any run of continuation bytes,
    stopping at the end of the string if no lead is found. *)
