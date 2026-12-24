(** The screen of the TRPG table calls these. A log has thousands of lines at
    most, so [nat] extracts to OCaml [int]. Disabling Extraction Optimize keeps
    every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascTrpgScreen Require Import TrpgScreenLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.eqb => "Stdlib.Int.equal".
Extract Inlined Constant Init.Nat.add => "(+)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "trpg_screen_laws.ml"
  opened
  follow.
