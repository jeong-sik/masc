From Coq Require Import ExtrOcamlBasic.
From MascKeeperFork Require Import KeeperForkLaws.

(* Only a positive configured slot count and lengths of in-memory lists. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant List.length => "Stdlib.List.length".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_fork_laws.ml" schedule relevance_of occupied settled transition quarantined replay_delivery issue_allowed reserve prepared may_launch.
