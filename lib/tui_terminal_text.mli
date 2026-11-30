(** Pure projections of external text for terminal display.
    This boundary owns escaping, independently of JSON decoding. *)

val escape_invisible : string -> string
(** Draw bidi controls, zero-width characters and tag characters (U+061C,
    U+200B-U+200F, U+202A-U+202E, U+2066-U+2069, U+FEFF, U+E0000-U+E007F) as
    their own escape text: [\uXXXX] inside the basic plane and [\UXXXXXXXX]
    above it, since the tag block needs five digits. A terminal draws them as
    nothing, so without this the glyphs an operator reads can differ from the
    bytes an approval hash covers (Trojan Source, CVE-2021-42574; spelling
    ASCII in tag characters is the same trick without the bidi). Two
    exceptions are characters a reader can see the effect of, and each is
    admitted by its neighbours rather than by a list: a zero-width joiner
    between two pictographs (UAX #29 GB11), and a subdivision flag -- U+1F3F4,
    three to seven tag characters in the lowercase-and-digit shape UTS #51
    gives a subdivision code, then the terminator U+E007F -- which is kept
    whole or escaped whole. Tag characters outside that shape are drawn even
    behind a flag: the wider grammar spells sentences, and a flag is all a
    reader would see of them. {!sanitize_terminal_text} routes through here,
    so the rule lives in one place. *)

val sanitize_terminal_text : string -> string
(** Escape C0, DEL, raw C1 bytes, UTF-8 encoded C1 code points, malformed
    UTF-8 bytes, and the invisible code points {!escape_invisible} names, so
    external values form one printable terminal row. A literal backslash that
    introduces one of the spellings this boundary itself emits ([\xNN],
    [\uXXXX], [\UXXXXXXXX]) is drawn as [\\], so text typed as an escape stays
    distinct from the same spelling drawn for a real control byte (#47373); a
    backslash that introduces no such spelling is copied as it came. One
    consequence is a design decision, not an accident: re-sanitizing doubles a
    lone notation spell once (the boundary's own notation included, since its
    origin is lost at the pass boundary) and copies an already-escaped pair
    whole, so a text settles by its second re-pass; per-pass idempotency holds
    only where the input carries no control byte and no such spelling. Call at
    the terminal rendering boundary; decoded records intentionally retain
    their raw typed value for non-terminal consumers. *)

val sanitize_terminal_lines : string -> string
(** [sanitize_terminal_lines text] keeps each LF of [text] as a line break and
    puts every line between them through {!sanitize_terminal_text}, so each
    other control byte -- a tab, a carriage return, an ESC -- is drawn as its
    visible escape rather than sent to the terminal or folded into a space.
    For a text read whole, where a reader must see what the bytes are. *)
