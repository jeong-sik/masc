(** Where a JSON value ends, found as Python's C scanner finds it, before
    Yojson parses the text. Yojson alone takes comments, bare keys and raw
    control characters inside strings, which json.loads refuses. *)

val max_depth : int
(** 512: how deep objects and arrays may nest. Python's default parser
    fails near 1000. *)

val skip_space : string -> int -> int
(** Skip JSON whitespace starting at a byte offset. *)

val scan : string -> int -> (int * int, string) result
(** [scan text start] reads one value after any JSON white space at
    [start]: RFC 8259 JSON plus the [NaN], [Infinity] and [-Infinity]
    tokens json.loads takes by default. It gives the offset just past the
    value and the offset past the white space after it. Refused, with the
    byte offset: a comment, a key that is not a string, a trailing comma, a
    raw control character inside a string, a bad escape, a leading zero,
    and nesting deeper than {!max_depth}. A number ends where Python's
    does: [1.] is the number [1] followed by text the caller refuses. *)
