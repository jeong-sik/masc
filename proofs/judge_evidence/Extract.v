(** The host walks the calls of a turn with these two before it writes a
    question for a judge. ExtrOcamlBasic loads the extraction plugin. Disabling
    Extraction Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascJudgeEvidence Require Import JudgeEvidenceLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "judge_evidence_laws.ml" newest_that_fit held.
