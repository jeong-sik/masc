(** JSON as the signal-triggers bridge read and wrote it in Python.

    The reader is [strict_json_loads] of [detectors.py]: [json.loads] that
    refuses nesting deeper than {!max_depth} and the [NaN], [Infinity] and
    [-Infinity] tokens. The writer is
    [json.dumps(value, separators=(",", ":"), allow_nan=False)], which keeps
    Python's default [ensure_ascii=True]: the bridge signs those bytes. *)

val max_depth : int
(** 64, [MAX_JSON_DEPTH]: how deep arrays and objects may nest. *)

val max_integer_digits : int
(** 4300: the most digits an integer may have, the limit Python's [int]
    puts on reading a decimal string (its default
    [sys.get_int_max_str_digits()]). [json.loads] refuses a longer one. *)

val of_string : string -> (Yojson.Safe.t, string) result
(** The value of a UTF-8 JSON text, read as [strict_json_loads] reads it.

    - Nesting is counted on the text before it is read, as
      [_check_json_nesting_depth] counts it: an opening bracket outside a
      string past depth {!max_depth} refuses the text.
    - The text is read as strictly as [json.loads]
      ({!Addon_records.Json.of_string}): comments, bare keys, trailing
      commas, raw control characters in strings, leading zeros and text
      after the value are refused.
    - An object that names a key twice keeps the key where it first
      appears, with the value it last has, as a Python dict does.

    Refused where Python accepted, on purpose:
    - A number that overflows to an infinity, such as [1e400]. Python read
      it as [inf] and then failed to write it; here it fails at reading.
    - A [\uXXXX] escape that leaves a surrogate unpaired. Python kept it in
      the string; an OCaml string holds UTF-8, which has no form for it. *)

type unwritable =
  | Not_finite of float  (** NaN or an infinity. *)
  | Not_utf8  (** A string or key that is not valid UTF-8. *)
  | Repeated_key of string  (** An object that names a key twice. *)
  | Not_an_int
      (** An [`Intlit] whose text is not what Python writes for an int:
          an optional minus, then [0] or digits that do not start with
          [0], at most {!max_integer_digits} of them. The text would be
          written as it is, so ["1,\"k\":2"] would add a key. *)

val to_string : Yojson.Safe.t -> (string, unwritable) result
(** [json.dumps(value, separators=(",", ":"), allow_nan=False)]: keys in
    the order given, every character outside U+0020 to U+007E escaped
    ({!Addon_records.Json.dumps} with [~ensure_ascii:true]), floats as
    Python's [repr]. Every [`Intlit] is checked first; then a NaN or
    infinite float, a string that is not UTF-8 and a key named twice are
    refused. *)
