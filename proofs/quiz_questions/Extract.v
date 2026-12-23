(** The quiz worker calls this for each question that the author wrote.
    Disabling Extraction Optimize keeps every constructor named in each
    match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascQuizQuestions Require Import QuizQuestionLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "quiz_question_laws.ml"
  check.
