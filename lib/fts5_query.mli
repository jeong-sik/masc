(** What a search asks of a SQLite FTS5 table.

    A table with the trigram tokenizer finds a word of three characters or more.
    It cannot find a shorter one, so the rows are read and each text is judged
    with {!String_util.contains_query_term_ci}. No SQL [LIKE] does it: that
    expression grows with the number of words, and takes ["C3"] inside
    ["AC30"] for a word (RFC curator-ranks-each-short-term-once). *)

val phrase : string -> string
(** The text as one FTS5 string, whatever characters it holds. *)

type words =
  { matching : string option
        (** The FTS5 expression of the words the trigram table finds: a row with
            any of them matches. *)
  ; short : string list  (** The words to judge in the text. *)
  }

val words : string list -> words option
(** [None] when there is no word. *)

val matched_once : table:string -> match_param:int -> string
(** The rows that parameter [match_param] matches, as the CTE [f] with the
    columns [rowid] and [score] (bm25), for a LEFT JOIN on [rowid]. *)

val full_text_score : Sqlite3.stmt -> int -> (float option, string) result
(** A column that holds a bm25 score, or NULL for a row the expression did not
    match. *)

val score : words -> full_text:float option -> string -> float option
(** The score of a row with this text: its bm25 score, 0 without one, less one
    for each short word the text holds. The lower the better. [None] when
    neither found the row. *)
