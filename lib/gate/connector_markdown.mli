(** Display-only Markdown shared by connector message readers. *)

val escape_cell : string -> string
(** Preserve literal cell content on one physical line. *)

val table : header:string list -> rows:string list list -> string option
(** One header followed by at least one equally wide nonempty row.
    The result starts a new paragraph after its caller's caption. *)
