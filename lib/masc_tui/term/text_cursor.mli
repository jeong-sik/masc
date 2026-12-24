(** Edits a text at its cursor. Every input of the TUI reads its keys and
    changes its text here, so a key does the same thing in the chat, in a form,
    in a setting and in a filter.

    A character is what a reader sees as one: an extended grapheme cluster. A
    cursor is a byte offset between two of them. An offset inside one, before
    the text or past its end is read as the nearest place before it, so no
    character is cut in two. *)

type move =
  | Left
  | Right
  | Word_left  (** The start of the word before the cursor. *)
  | Word_right  (** The start of the word after the one the cursor is in. *)
  | Line_up  (** The same column of the line above, or the start of the text. *)
  | Line_down  (** The same column of the line below, or the end of the text. *)
  | Line_start
  | Line_end
  | Text_start
  | Text_end

(** White space and ['/'] stand between words, so a path is taken one part at
    a time. *)
type edit =
  | Insert of string
  | Backspace
  | Delete
  | Kill_word  (** Back to {!Word_left}. *)
  | Kill_line_start
      (** Back to {!Line_start}; at the start of a line, the line break before
          it. *)
  | Move of move

val edit_of_key : Input_decoder.key_event -> edit option
(** What a key does to a text that holds the cursor. [None] is a key that does
    not edit, such as Enter, Tab, Escape and the keys that move between
    lines. *)

val apply : edit -> text:string -> cursor:int -> string * int
(** The text after the edit, and the cursor in it. *)

val edit_at_end_of_key : Input_decoder.key_event -> (string -> string) option
(** What a key does to an input that has no cursor and is edited at its end,
    such as a filter. [None] also for a key that only moves the cursor or takes
    what is after it. *)

val at_end : edit -> string -> string
(** The text after an edit at its end. *)
