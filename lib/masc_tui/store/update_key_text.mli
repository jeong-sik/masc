(** What one key press types: its character, whether it prints, and Korean input. *)

val is_printable_key : Masc_tui_keymap.Keymap.Input.key_event -> bool

val strip_newlines : string -> string

val is_korean_char : string -> bool

val key_char_opt : Masc_tui_keymap.Keymap.Input.key -> string option
