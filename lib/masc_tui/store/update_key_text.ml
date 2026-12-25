open Masc_tui_keymap

let is_printable_key (ev : Keymap.Input.key_event) =
  (not ev.mods.ctrl) && not ev.mods.alt

let types character (ev : Keymap.Input.key_event) =
  is_printable_key ev
  && Keymap.Input.equal_key ev.key (Keymap.Input.Char character)

let holds_ctrl character (ev : Keymap.Input.key_event) =
  ev.mods.ctrl && (not ev.mods.alt)
  && Keymap.Input.equal_key ev.key (Keymap.Input.Char character)

let holds_only_ctrl character (ev : Keymap.Input.key_event) =
  holds_ctrl character ev && not ev.mods.shift

let is_plain_escape (ev : Keymap.Input.key_event) =
  is_printable_key ev && Keymap.Input.equal_key ev.key Keymap.Input.Escape

let strip_newlines s =
  String.map (function '\n' | '\r' -> ' ' | c -> c) s

let is_korean_char (s : string) =
  if String.length s = 0 then false
  else
    let d = String.get_utf_8_uchar s 0 in
    if not (Uchar.utf_decode_is_valid d) then false
    else
      let cp = Uchar.to_int (Uchar.utf_decode_uchar d) in
      (cp >= 0xAC00 && cp <= 0xD7A3)
      || (cp >= 0x3131 && cp <= 0x318E)
      || (cp >= 0x1100 && cp <= 0x11FF)

let key_char_opt = function
  | Keymap.Input.Char s -> Some s
  | Keymap.Input.Enter
  | Keymap.Input.Tab
  | Keymap.Input.Backspace
  | Keymap.Input.Escape
  | Keymap.Input.Delete
  | Keymap.Input.Insert
  | Keymap.Input.Up
  | Keymap.Input.Down
  | Keymap.Input.Left
  | Keymap.Input.Right
  | Keymap.Input.Home
  | Keymap.Input.End
  | Keymap.Input.Page_up
  | Keymap.Input.Page_down
  | Keymap.Input.Function _ ->
      None
