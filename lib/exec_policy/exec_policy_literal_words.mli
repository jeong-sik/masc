(** Neutral literal-word projections from typed Shell IR. *)

val flat_stage_words : Masc_exec.Shell_ir.t -> string list
(** The words of every stage, those inside a substitution included. A variable
    and a substitution stand as a placeholder in the word that holds them. The
    result is for redacted logging only and carries no authorization meaning. *)
