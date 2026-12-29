(** Replace invalid UTF-8 bytes with U+FFFD and disallowed control
    characters with spaces.

    OCaml strings are byte sequences with no UTF-8 guarantee.
    When tool results or LLM responses contain truncated multi-byte
    sequences or raw bytes from file reads, Yojson passes them
    through without validation.  Some providers (Glm/BigModel)
    reject the resulting JSON with parse errors.  Control characters
    (0x00-0x1F except LF/CR/TAB, plus DEL) break prompt formatting.

    Validity follows the Unicode standard via the OCaml Stdlib UTF-8
    decoder, so overlong encodings, UTF-16 surrogates, and code points
    above U+10FFFF are rejected (a byte-length check alone cannot).

    Valid UTF-8 with no control chars is passed through unchanged.
    The function runs in O(n) with a fast-path that avoids allocation
    when the input is already clean.

    @stability Internal
    @since 0.93.1
    @since 0.138.0 — control character sanitization
    @since 0.139.0 — UTF-8 validation delegated to the Stdlib decoder *)

val codepoint_count : string -> int option
(** Count Unicode scalar values in the original bytes. Malformed UTF-8 has
    no count. No normalization, grapheme grouping or repair is performed. *)

val sanitize : string -> string

val repair_invalid_utf8 : string -> string
(** Replace only invalid UTF-8 bytes with U+FFFD. Valid UTF-8 is returned
    unchanged, control characters included. Use it where bytes must become
    JSON-safe text but the caller does not want {!sanitize}'s control
    character rewrite. *)
