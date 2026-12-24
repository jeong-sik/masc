(** The judgment and the speaker. The tables that the judgment replaces exist
    for the proofs and are not extracted. ExtrOcamlBasic loads the extraction
    plugin. Disabling
    Extraction Optimize keeps every constructor named in each match, so the
    module compiles under MASC's [-w +4+32+69 -w +33+37 -warn-error +a]
    policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascSlackTurnAdmission Require Import SlackTurnAdmissionLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "slack_turn_admission_laws.ml"
  judge_person judge_operator spoken_by_of person_of.
