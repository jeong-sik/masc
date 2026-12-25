(** The Design Studio worker calls these. Numbers of drafts and versions are small
    counts, and the parts of a share are below 2^31, so [nat] extracts to OCaml [int].
    Disabling Extraction Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascDesignRecords Require Import DesignRecordsLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant Init.Nat.mul => "( * )".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant List.existsb => "Stdlib.List.exists".
Extract Inlined Constant List.forallb => "Stdlib.List.for_all".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "design_records_laws.ml"
  number
  held
  kind
  next.
