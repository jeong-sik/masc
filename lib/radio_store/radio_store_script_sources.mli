(** The addresses whose text belongs to the judgment of a script. *)

val cited :
  Radio_store_database.t -> Radio_store_script.kept -> (string list option, string) result
(** What a presenter cites, or the article behind a story of the newsroom.
    A guest's answer cites nothing. [None] when the newsroom no longer has the
    edition that the script reads. *)

val behind_the_question :
  Radio_store_database.t -> Radio_store_script.kept -> (string list, string) result
(** For a guest's answer, what the presenter cited in the question and the
    report that opened the conversation, which the guest read with it. The guest
    does not cite them, so an approval does not have to confirm them. Empty for
    the others. *)
