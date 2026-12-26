(** The Design Studio worker calls these. Numbers of drafts and versions are small
    counts, so [nat] extracts to OCaml [int]. The numbers of a share can be any [int]:
    [held] multiplies none before it has looked at all of them. Disabling Extraction
    Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlZInt.
From Stdlib Require Import BinInt.
From Corelib Require Import BinNums.PosDef.
From MascDesignRecords Require Import DesignRecordsLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant Z.mul => "( * )".
Extract Inlined Constant Z.leb => "(<=)".
Extract Inlined Constant Z.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
(** Nothing below calls these. The three on [Z] are defined by them, and what is inlined
    is not printed. *)
Extract Inlined Constant Z.compare => "Stdlib.Int.compare".
Extract Inlined Constant PosDef.Pos.succ => "Stdlib.Int.succ".
Extract Inlined Constant PosDef.Pos.add => "(+)".
Extract Inlined Constant PosDef.Pos.add_carry => "(fun x y -> x + y + 1)".
Extract Inlined Constant PosDef.Pos.mul => "( * )".
Extract Inlined Constant PosDef.Pos.compare => "Stdlib.Int.compare".
Extract Inlined Constant PosDef.Pos.compare_cont => "(fun _ -> Stdlib.Int.compare)".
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
