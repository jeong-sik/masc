(** JSON text as Python's [json.dumps] writes it, with [ensure_ascii=False]
    unless asked otherwise, so the log lines, kept bodies and digests of a
    package stay byte for byte what its Python worker wrote. Also the few
    Python string rules the records read by: what [str.strip] removes, and
    [repr] for refusals. *)

type unwritable =
  | Not_finite of float  (** NaN or an infinity, with [allow_nan=False]. *)
  | Not_utf8  (** A string or key that is not valid UTF-8: a Python string
                  that held it could not be encoded. *)
  | Repeated_key of string
      (** An object that names a key twice. A Python dict cannot hold one. *)

val describe : unwritable -> string
(** Python's [ValueError] text for [Not_finite]
    (["Out of range float values are not JSON compliant: nan"]); a plain
    sentence for the other two. *)

type separators =
  | Compact  (** [(",", ":")] *)
  | Spaced  (** Python's default [(", ", ": ")] *)

val dumps :
  ?ensure_ascii:bool -> sort_keys:bool -> separators:separators -> allow_nan:bool -> Yojson.Safe.t ->
  (string, unwritable) result
(** The text [json.dumps] writes: strings escape only the double quote, the
    backslash and the control characters below U+0020 (newline, return,
    tab, backspace and form feed by name, the rest as a [u00XX] escape) and
    keep every other character as UTF-8. With [~ensure_ascii:true] (Python's
    default; [false] when left out, as the records write) every character
    outside U+0020 to U+007E is escaped instead: the named ones as before,
    the rest as a lowercase [uXXXX] escape, a character past U+FFFF as its
    UTF-16 surrogate pair. Floats
    are written as Python's [repr] ({!float_repr}); [`Intlit] digits as they
    are. With [allow_nan] a non-finite float is [NaN], [Infinity] or
    [-Infinity]. With [sort_keys] the keys of each object are in code point
    order. A float refusal comes first; invalid UTF-8 is reported only after
    the whole value is written, as Python's encode does. *)

val writable : Yojson.Safe.t -> (unit, unwritable) result
(** Whether {!dumps} with [allow_nan:false] writes the value, without
    writing it: [Ok ()] exactly when it would. *)

val digest : Yojson.Safe.t -> (string, unwritable) result
(** The lowercase SHA-256 of [dumps ~sort_keys:true ~separators:Compact
    ~allow_nan:false], the digest the 0.6.x Python quiz worker gave a
    body. Floats are digested: a page's records carry the host's float
    times. *)

val digest_of_values : Yojson.Safe.t list -> (string, string) result
(** {!digest} of these values in one array, with the refusal as text. The radio
    names what belongs together so ([identity] in addons/radio/models.py). *)

val float_repr : float -> string
(** Python's [repr] of a finite float: the shortest digits that read back
    as the same float; fixed notation from 1e-4 up to 1e16, otherwise an
    exponent of at least two digits ([1e+16], [1.5e-05]). An integral value
    keeps [.0]. Raises [Invalid_argument] for NaN or an infinity. *)

val repr : Yojson.Safe.t -> string
(** Python's [repr] of the value json.loads gives for it: [None], [True],
    ['text'], [[1, 2]], [{'a': 1}]. Used in refusal texts. *)

val str : Yojson.Safe.t -> string
(** Python's [str] of that value: a string as it is, anything else as its
    {!repr}. *)

val repr_string : string -> string
(** Python's [repr] of a string: single quotes unless the text holds a
    single quote and no double quote; backslash, the quote, [\t], [\n],
    [\r] escaped; other characters below U+0020 and U+007F to U+00A0 and
    U+00AD as [\xNN]. Python also escapes the rarer non-printable
    characters past U+00AD; this keeps them as they are. *)

val stripped : string -> string
(** What Python's [str.strip()] leaves. Bytes that are not UTF-8 are not
    white space. *)

val is_blank : string -> bool
(** Whether Python's [str.strip()] leaves nothing: every character is one of
    the 29 code points Python counts as white space. A string that is not
    valid UTF-8 is not blank. *)

val words : string -> string list
(** What Python's [str.split()] gives: the parts between white space. *)

val contains : string -> sub:string -> bool
(** Python's [sub in text]. The empty [sub] is in every text. *)

val repeated : string list -> string option
(** The first of the names, in code point order, that occurs twice. *)

val max_depth : int
(** 512: how deep objects and arrays may nest in text {!of_string} reads. *)

val of_string : string -> (Yojson.Safe.t, string) result
(** The value of a JSON text, read as strictly as Python's [json.loads]: RFC
    8259 JSON in UTF-8, plus the [NaN], [Infinity] and [-Infinity] tokens
    json.loads takes by default (the field readers then refuse NaN where
    Python does). Refused: text that is not UTF-8, comments, keys that are
    not strings, trailing commas, a raw control character inside a string,
    leading zeros, text after the value, and nesting deeper than
    {!max_depth}. A lone high surrogate escape, which Python reads into a
    string it cannot encode, is refused here. Repeated keys are kept for
    the readers to refuse. *)

val of_private_file_contents : string -> (Yojson.Safe.t, string) result
(** As {!of_string}, accepting an optional UTF-8 BOM at the start of a
    file. Diagnostics never quote file contents. Byte offsets from the
    scanner count from the beginning of the file, including the BOM. *)

val prefix_of_string : string -> int -> (Yojson.Safe.t, string) result
(** The one value that starts at the offset, after any JSON white space,
    read as {!of_string} reads; what follows it is ignored, as Python's
    [raw_decode] ignores it. *)
