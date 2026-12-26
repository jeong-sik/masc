(** Which part of a draft a narrow composer shows. Columns are terminal
    columns, offsets are bytes. *)

val locate : string -> cursor:int -> int * int
(** The line that byte offset [cursor] is in, counted from 0, and the offset
    inside that line. [cursor] is an offset of the text; at a line's end it is
    still in that line. *)

val pan : max_width:int -> cursor_byte:int -> string -> string * int
(** The part of one line that fits [max_width] columns with the cursor in it,
    and the column the cursor is at there. From 8 columns up, ["‹"] and ["›"]
    say that the line goes on. Cuts between grapheme clusters. *)
