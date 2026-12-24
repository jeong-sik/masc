(** The Music Studio worker calls these. Ticks and sizes are bounded, so [nat]
    extracts to OCaml [int]. [happens] and [shown] are for the proofs and stay
    out of the extracted module. Disabling Extraction Optimize keeps every
    constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascStudioArrangements Require Import StudioArrangementLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.sub => "(fun x y -> if x <= y then 0 else x - y)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant List.map => "Stdlib.List.map".
Extract Inlined Constant List.forallb => "Stdlib.List.for_all".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "studio_arrangement_laws.ml"
  enters
  told
  new_request
  keeper_reads
  hand_in
  let_it_go
  save_it
  go_ahead
  after_saving
  share
  carries.
