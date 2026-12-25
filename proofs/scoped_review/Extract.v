(** The Gate calls these when a rule's question is put, when a decision about it
    is stored, and when a call is run on an approval. The world of the proofs
    stays out of the extracted module. Disabling Extraction Optimize keeps every
    constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascScopedReview Require Import ScopedReviewLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "scoped_review_laws.ml"
  asked_as
  mode_lets_judge_review
  judge_takes
  modes_decide
  answer_of
  still_answers
  may_spend
  attempt
  may_share
  first_answer.
