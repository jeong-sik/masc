(** Neutral literal-word projections from typed Shell IR. *)

val stage_words : Masc_exec.Shell_ir.t -> string list list
(** Each executable and its arguments stay together. A substitution has
    its own stage after the one that contains it. A variable
    and a substitution stand as a placeholder in the word that holds them. The
    result is for redacted logging only and carries no authorization meaning. *)
