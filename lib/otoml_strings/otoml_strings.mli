(** TOML source text rewritten so Otoml 1.0.5 reads its strings as TOML 1.0
    does. The keeper loader and the line editor both pass text through it
    before Otoml, so the two read an escape as the same key or value. *)

val value_kind : Otoml.t -> string
(** What a TOML value is, in words: ["integer"], ["inline table"],
    ["array of tables"]. For the sentence that refuses a value of another kind. *)

val normalize : string -> string * bool
(** [normalize text] is [(normalized, single_line_break)]. Inside basic
    strings, each hex character after a four-digit [\u] escape becomes an
    escape of its own, and a multi-line basic string that opens on [\] or a
    quote gets an escaped first newline for Otoml to trim. A multi-line
    literal string that closes becomes the basic string with the same value. Comments,
    one-line literal strings and everything outside strings are copied
    unchanged. [single_line_break] is [true] when a one-line basic or literal
    string holds a physical line break. *)

val parse : string -> (Otoml.t, string) result
(** Otoml's reading of [fst (normalize text)]. *)

val normalize_source : string -> string
(** Normalize CRLF and string escapes for reading a manifest. *)

val normalize_editor_source : string -> (string, string) result
(** As {!normalize_source}, rejecting physical line breaks in single-line
    strings so a source editor cannot delete the following lines. *)

val quote : string -> string
(** [quote value] is [value] as a TOML basic string, quotes included. A quote, a backslash and
    every control character are escaped. *)
