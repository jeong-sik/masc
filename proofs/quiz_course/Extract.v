(** The operator quiz calls these. A quiz has few questions, so [nat] extracts
    to OCaml [int]. The history of one quiz is only for the proofs and stays out
    of the extracted module. Disabling Extraction Optimize keeps every
    constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascQuizCourse Require Import QuizCourseLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "quiz_course_laws.ml"
  still_writing
  when_answered
  when_failed
  when_another_opens
  free_to_ask
  may_pose
  wanted
  in_order
  refusal_ends_it
  when_all_is_read
  with_the_last_read
  told
  smaller
  after_a_refusal
  choose
  when_chosen.
