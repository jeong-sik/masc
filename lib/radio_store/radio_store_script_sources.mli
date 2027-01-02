(** The addresses whose text belongs to the judgment of a script. *)

val cited :
  Radio_store_database.t -> Radio_store_script.kept -> (string list option, string) result
(** What a presenter cites, or the article behind a story of the newsroom.
    A guest's answer cites nothing. [None] when the newsroom no longer has the
    edition that the script reads. *)
