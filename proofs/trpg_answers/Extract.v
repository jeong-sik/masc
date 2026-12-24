(** The TRPG table calls these. Rounds are few, so [nat] extracts to OCaml
    [int]. Disabling Extraction Optimize keeps every constructor named in each
    match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascTrpgAnswers Require Import TrpgAnswerLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "trpg_answer_laws.ml"
  takes
  keep
  ending_of
  listed
  sent
  most_rounds.
