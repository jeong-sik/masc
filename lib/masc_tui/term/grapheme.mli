(** UAX #29 grapheme cluster segmentation, UAX #11 cell widths, ASCII fast path,
    and ingress control-character stripping for terminal injection safety. *)

type cluster = {
  start_offset : int;
  end_offset : int;
  cell_width : int;
}

val utf8_scalar_byte_length : char -> int option
(** Expected UTF-8 scalar byte length from a leading byte, or [None] if invalid. *)

val is_simple_ascii_or_cjk_hangul : string -> bool
(** True when every scalar is printable ASCII, a non-combining width-1 UI
    symbol, precomposed Hangul syllable, or CJK Unified Ideograph. Zero
    allocation. *)

val is_simple_ascii_or_cjk_hangul_from : string -> start:int -> bool
(** Same as {!is_simple_ascii_or_cjk_hangul}, starting from byte offset [start]
    when the prefix [0 .. start - 1] is already known to be printable ASCII. *)

val sanitize_controls : string -> string
(** Strip raw ANSI CSI/OSC sequences, C0/DEL/C1 control characters, and unsafe
    default-ignorable invisibles (bidi overrides, lone joiners/selectors, tag
    spoofing) while keeping printable ASCII, Korean/CJK, and valid emoji
    sequences intact. Zero-allocation fast path for printable ASCII. *)

val reveal_hidden : string -> string
(** Replace every scalar a terminal would draw as nothing with a visible
    mark, for text a reader approves or inspects byte for byte. A line feed
    becomes [↵] (U+21B5) so the text stays on one row. Other C0 controls and
    DEL become their Control Pictures (ESC is [␛], NUL is [␀], tab is [␉]).
    A scalar whose general category is Cc, Cf, Zl or Zp, a space (Zs) other
    than U+0020, or a Default_Ignorable_Code_Point scalar becomes
    [<U+XXXX>], e.g. [<U+200B>], [<U+202E>] and [<U+00A0>]. A byte that is not valid UTF-8 becomes [<0xNN>]. The ZWJ
    inside an emoji and the selector after a text-default emoji stay, as in
    {!sanitize_controls}. Every scalar {!sanitize_controls} drops is
    replaced, so [sanitize_controls (reveal_hidden s)] is
    [reveal_hidden s]. A literal mark in the input, such as the text
    [<U+200B>], is drawn the same as the replaced scalar. *)

val iter_all_clusters :
  string -> (start_offset:int -> end_offset:int -> cell_width:int -> unit) -> unit
(** Iterate the UAX #29 extended grapheme clusters of any text, in order and
    leaving out nothing: a control character, an invisible one and a byte that
    is not UTF-8 come with [cell_width] 0. *)

val iter_sanitized_clusters :
  string -> (start_offset:int -> end_offset:int -> cell_width:int -> unit) -> unit
(** Iterate UAX #29 extended grapheme clusters directly over an already-sanitized
    string (output of {!sanitize_controls}) without re-sanitizing. Offsets index
    the passed string directly. *)

val iter_clusters :
  string ->
  (text:string -> start_offset:int -> end_offset:int -> cell_width:int -> unit) ->
  unit
(** Sanitize [s] once via {!sanitize_controls} and iterate UAX #29 clusters.
    The callback receives [~text], the sanitized string indexed by
    [start_offset]..[end_offset], preventing accidental slicing of raw input. *)

val wrap_line : width:int -> string -> string list
(** Wrap one sanitized display line at grapheme boundaries, preserving spaces.
    An empty line yields one row. A cluster wider than the available cells
    occupies a row by itself. *)

val segment : string -> string * cluster list
(** Return [(sanitized_text, clusters)] where every {!cluster}'s offsets index
    [sanitized_text]. *)
val split_clusters : string -> (string * int) list
val display_width : string -> int
(** Exact terminal column width after control stripping. Fast-paths printable ASCII. *)

val truncate_to_width : max_width:int -> ?ellipsis:string -> string -> string
(** Truncate cleanly on a grapheme cluster boundary so the returned string fits
    within [max_width] terminal columns (appending [ellipsis], default ["…"],
    when truncated and space permits). *)

val suffix_within_width : limit:int -> string -> string
(** Keep the longest suffix of the sanitized text that fits within [limit]
    terminal columns, cut on a grapheme cluster boundary. Returns [""] when
    [limit <= 0]. No ellipsis is added. *)

val pad_right : width:int -> string -> string
(** Fit [s] to exactly [width] terminal display columns: truncate cleanly on a
    grapheme cluster boundary when wider than [width], or right-pad with ASCII
    spaces when narrower. *)
