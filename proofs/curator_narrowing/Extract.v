From Stdlib Require Import ExtrOcamlBasic.
From MascCuratorNarrowing Require Import CuratorNarrowingLaws.

(* All sizes come from OCaml lists and validated positive request limits.
   Preserve tail-recursive traversals on long backlogs. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant List.length => "List.length".
Extract Inlined Constant List.firstn => "List.take".
Extract Inlined Constant List.skipn => "List.drop".
Extract Inlined Constant PeanoNat.Nat.div2 => "(fun n -> n / 2)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "workspace_memory_narrowing_laws.ml"
  combine_wake free_for_walk all_refused refusal_marks decide_unanswered remember_size
  take_request halves in_pool request_cap may_publish lane_at_rest.
