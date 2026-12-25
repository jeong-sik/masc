(** What one key press types: its character, whether it prints, and Korean input. *)

val is_printable_key : Masc_tui_keymap.Keymap.Input.key_event -> bool
(** Neither Ctrl nor Alt is held. It is asked of arrows and Escape too. *)

val types : string -> Masc_tui_keymap.Keymap.Input.key_event -> bool
(** Whether the key types this character. *)

val holds_ctrl : string -> Masc_tui_keymap.Keymap.Input.key_event -> bool
(** Whether the key is Ctrl and this character, with or without Shift. *)

val holds_only_ctrl : string -> Masc_tui_keymap.Keymap.Input.key_event -> bool
(** As {!holds_ctrl}, without Shift. *)

val is_plain_escape : Masc_tui_keymap.Keymap.Input.key_event -> bool

val strip_newlines : string -> string

val is_korean_char : string -> bool

val key_char_opt : Masc_tui_keymap.Keymap.Input.key -> string option
