(** The operator quiz calls these. Counts are small, so [nat] extracts to OCaml
    [int]. Which logs are allowed is only for the proofs and stays out of the
    extracted module. Disabling Extraction Optimize keeps every constructor
    named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascQuizGrades Require Import QuizGradeLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "quiz_grade_laws.ml"
  by_key
  judged
  worth_of
  standing_of
  may_open
  is_waited_for
  wants_a_grade
  unheard
  once_asked
  object_to
  replaced
  missed
  graded
  is_a_try
  owed
  streak
  tallied
  in_the_score
  recovered
  scored_in
  most_missed.
