val strip_one_final_newline : string -> string
(** One final [CRLF], [LF] or [CR] is dropped and the rest is kept as
    written. A secret saved by an editor or [echo] ends in one newline that
    is not part of the secret; a second newline, or white space anywhere
    else, is. *)
