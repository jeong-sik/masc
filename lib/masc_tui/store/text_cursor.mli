(** Edits a line of text at its cursor, one character of UTF-8 at a time. *)

val drop_last_utf8 : string -> string

val insert_at_cursor : text:string -> cursor:int -> insert:string -> string * int

val backspace_at_cursor : text:string -> cursor:int -> string * int

val delete_at_cursor : text:string -> cursor:int -> string * int

val move_cursor_utf8 :
  [ `Left | `Right | `Home | `End ] -> text:string -> cursor:int -> int

val kill_to_start : text:string -> cursor:int -> string * int

val kill_word_back : text:string -> cursor:int -> string * int
