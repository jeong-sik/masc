(** Edits a text at its cursor. Every input of the TUI edits through here, so a
    key does the same thing in the chat, in a form and in a setting.

    [cursor] is a byte offset. An offset inside a character of UTF-8, before
    the text or past its end is moved to the nearest character start at or
    before it, so no character is cut in two. The functions that change the
    text answer the new text and the new cursor, and the ones that only move
    answer the new cursor. *)

val insert : text:string -> cursor:int -> string -> string * int

val backspace : text:string -> cursor:int -> string * int
(** Takes the character before the cursor. *)

val delete : text:string -> cursor:int -> string * int
(** Takes the character after the cursor. *)

val kill_word : text:string -> cursor:int -> string * int
(** Takes everything back to {!word_left}. *)

val kill_line_start : text:string -> cursor:int -> string * int
(** Takes everything back to {!line_start}; at the start of a line, the line
    break before it. *)

val move : [ `Left | `Right | `Home | `End ] -> text:string -> cursor:int -> int
(** One character to a side, or to an end of the whole text. *)

val word_left : text:string -> cursor:int -> int
(** The start of the word before the cursor. White space and ['/'] stand
    between words, so a path is taken one part at a time. *)

val word_right : text:string -> cursor:int -> int
(** The start of the word after the one the cursor is in. *)

val line_start : text:string -> cursor:int -> int
val line_end : text:string -> cursor:int -> int
