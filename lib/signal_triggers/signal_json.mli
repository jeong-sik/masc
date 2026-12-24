(** JSON as signals come in and go out: a strict reader, and a writer that gives
    the same bytes for the same value, which the bridge signs. *)

val max_depth : int
(** 64: how deep arrays and objects may nest. *)

val max_integer_digits : int
(** 4300: the most digits an integer may have. *)

val of_string : string -> (Yojson.Safe.t, string) result
(** The value of a UTF-8 JSON text. What it reads, {!to_string} can write.

    - Nesting is counted on the text before it is read: an opening bracket
      outside a string past depth {!max_depth} refuses the text.
    - Comments, bare keys, trailing commas, raw control characters in strings,
      leading zeros, the [NaN], [Infinity] and [-Infinity] tokens and text after
      the value are refused ({!Addon_records.Json.of_string}).
    - An object that names a key twice keeps the key where it first appears,
      with the value it last has.
    - A number that overflows to an infinity, such as [1e400], is refused.
    - A [\uXXXX] escape that leaves a surrogate unpaired is refused: UTF-8 has
      no form for it. *)

type unwritable =
  | Not_finite of float  (** NaN or an infinity. *)
  | Not_utf8  (** A string or key that is not valid UTF-8. *)
  | Repeated_key of string  (** An object that names a key twice. *)
  | Not_an_int
      (** An [`Intlit] whose text is not an integer in its shortest form: an
          optional minus, then [0] or digits that do not start with [0], at most
          {!max_integer_digits} of them. The text would be written as it is, so
          ["1,\"k\":2"] would add a key. *)

val to_string : Yojson.Safe.t -> (string, unwritable) result
(** No white space, keys in the order given, every character outside U+0020 to
    U+007E escaped, floats in the shortest text that reads back as the same
    float ({!Addon_records.Json.dumps} with [~ensure_ascii:true]). Every
    [`Intlit] is checked first; then a NaN or infinite float, a string that is
    not UTF-8 and a key named twice are refused. *)
