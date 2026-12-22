(** Display-only Markdown shared by connector message readers. *)

val spell_cell : string -> string
(** Literal cell content on one physical line, with Markdown's own
    characters behind backslashes. *)

val escape_cell : string -> string
(** {!spell_cell} after {!Secret_patterns.redact_text}. Mask here: a mask
    over the finished table does not know a token behind backslashes. *)

val table : header:string list -> rows:string list list -> string option
(** One header followed by at least one equally wide nonempty row.
    The result starts a new paragraph after its caller's caption. *)
