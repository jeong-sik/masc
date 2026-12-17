(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascBoardAttention Require Import BoardAttentionLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_board_attention_laws.ml"
  all_candidate_kinds
  all_candidate_actions
  candidate_decide
  all_partition_kinds
  all_progress_kinds
  progress_legal
  partition_legal
  Snapshot.failed Snapshot.advance Snapshot.continuation.
