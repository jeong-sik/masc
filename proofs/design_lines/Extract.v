(** The design studio's worker calls these with [String.equal]. Counts of lines and of
    names bound the recursion, so [nat] extracts to OCaml [int]. Disabling Extraction
    Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascDesignLines Require Import DesignLinesLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Datatypes.length => "Stdlib.List.length".
Extract Inlined Constant Datatypes.app => "Stdlib.List.append".
Extract Inlined Constant List.map => "Stdlib.List.map".
Extract Inlined Constant List.rev => "Stdlib.List.rev".
Extract Inlined Constant List.filter => "Stdlib.List.filter".
Extract Inlined Constant List.partition => "Stdlib.List.partition".
Extract Inlined Constant List.existsb => "Stdlib.List.exists".
Extract Inlined Constant List.find => "Stdlib.List.find_opt".
Extract Inlined Constant List.flat_map => "Stdlib.List.concat_map".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "design_lines_laws.ml"
  order
  amend
  take
  told.
