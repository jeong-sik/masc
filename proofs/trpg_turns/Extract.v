(** The TRPG table calls these. Rounds, choices and seats are few, so [nat]
    extracts to OCaml [int]. What one write leaves on the log is replayed only
    in the proofs and stays out of the extracted module. Disabling Extraction
    Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascTrpgTurns Require Import TrpgTurnLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "trpg_turn_laws.ml"
  waiting
  asked_seats
  has_declared
  operator_up
  chosen
  declaring
  operator_takes
  operator_declaring
  closing
  sitting
  telling_told
  telling_failed
  deciding
  ending
  when_measured
  opened
  counts
  read
  open_story
  open_decision
  open_question
  may_stop.
