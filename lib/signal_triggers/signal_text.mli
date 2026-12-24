(** Text for the codecs of this library. Strings here hold UTF-8; a byte that
    does not start a valid UTF-8 character is never whitespace. *)

val strip : string -> string
(** The text without whitespace at either end. Whitespace is U+0009 to U+000D,
    U+001C to U+0020, U+0085, U+00A0, U+1680, U+2000 to U+200A, U+2028, U+2029,
    U+202F, U+205F and U+3000. *)

val split : string -> string list
(** The runs of text between whitespace, none empty. *)

val decode_replace : string -> string
(** Valid UTF-8, each maximal invalid subpart replaced by one U+FFFD. *)

val of_latin1 : string -> string
(** ISO-8859-1 written as UTF-8: each byte one character. *)

val hex : string -> string
(** Two lowercase hex digits per byte. *)

val ascii_number : string -> [ `Number of int | `Not_digits | `Too_long ]
(** A run of ASCII digits [0] to [9], leading zeros allowed. [`Too_long] past
    {!Signal_json.max_integer_digits} characters. A value past one billion is
    given as one billion: every caller only compares it with bounds below that.
    [`Not_digits] for the empty text or any other character, the digits of other
    scripts included. *)
