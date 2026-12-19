(** Text as the Python bridge's [str] methods saw it, for the codecs of
    this library. Strings here hold UTF-8; a byte that does not start a
    valid UTF-8 character is never whitespace, as a surrogate-escaped byte
    was not in Python. *)

val is_space : Uchar.t -> bool
(** [str.isspace()] of one character, the set {!strip} removes. It is
    also what [\s] matches in a [str] pattern of Python's [re]. *)

val strip : string -> string
(** [str.strip()]: the text without whitespace at either end. Whitespace
    is what [str.isspace] accepts: U+0009 to U+000D, U+001C to U+0020,
    U+0085, U+00A0, U+1680, U+2000 to U+200A, U+2028, U+2029, U+202F,
    U+205F and U+3000. *)

val lstrip : string -> string
(** [str.lstrip()]: the text without whitespace at its start. *)

val split : string -> string list
(** [str.split()]: the runs of text between whitespace, none empty. *)

val decode_replace : string -> string
(** [bytes.decode("utf-8", "replace")]: valid UTF-8, each maximal invalid
    subpart replaced by one U+FFFD. *)

val decode_text_mode : string -> string
(** A command's output as [subprocess.run(..., text=True,
    encoding="utf-8", errors="replace")] gave it: {!decode_replace}, then
    each [\r\n] and each other [\r] turned into [\n]. *)

val of_latin1 : string -> string
(** [bytes.decode("iso-8859-1")] written as UTF-8: each byte one
    character. *)

val hex : string -> string
(** [bytes.hex()]: two lowercase hex digits per byte. *)

val ascii_number : string -> [ `Number of int | `Not_digits | `Too_long ]
(** A run of ASCII digits [0] to [9], leading zeros allowed, as
    [str.isdigit()] and [int()] read it for ASCII text. [`Too_long] past
    {!Signal_json.max_integer_digits} characters, where [int()] raised.
    A value past one billion is given as one billion: every caller only
    compares it with bounds below that. [`Not_digits] for the empty text
    or any other character, the non-ASCII digits Python accepted
    included. *)

val splitlines : string -> string list
(** [str.splitlines()]: the lines, without their ends. A line ends at
    U+000A to U+000D, U+001C to U+001E, U+0085, U+2028 or U+2029, and at
    CR LF as one end. A last line with no end is kept when it is not
    empty. *)

val split_first : string -> (string * string) option
(** [str.split(None, 1)] when it gives two parts: the first run of text
    between whitespace, and the rest after the whitespace that follows it.
    [None] when the text holds fewer than two runs. *)

val lower : string -> string
(** [str.lower()]: each character's full lowercase mapping (U+0130 is
    two characters), and a capital sigma at the end of a word as a final
    sigma, the context CPython checks. The mappings are uucp's
    ({!Uucp.unicode_version}); Python 3.14 used Unicode 16.0, so a
    character added since may map differently. An invalid byte stays as
    it is. ASCII text costs one copy; other text four bytes a character
    more. *)

val occurs : sub:string -> string -> bool
(** [sub in text]: whether [sub] appears in the text. On valid UTF-8 a
    byte match is a character match. Linear in the text. *)

val decimal : Uchar.t -> int option
(** The digit a decimal character stands for: what [\d] of a [str]
    pattern matches and [int()] reads, in any script. *)

val int_of_word : string -> int option
(** [int(word)] for a word with no whitespace, as {!split_first} cuts
    one: one optional sign, then decimal digits ({!decimal}) with single
    underscores between them. [None] where [int()] raised, and for a
    value an OCaml [int] cannot hold, which Python kept. A word holds no
    character [int()] would trim: its whitespace (ASCII's six and every
    non-ASCII space) is part of the set {!split_first} cuts at. *)
