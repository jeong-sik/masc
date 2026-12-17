From Stdlib Require Import ExtrOcamlBasic.
From MascWriterObservation Require Import WriterObservationLaws.

(* Counts and offsets have been validated before arithmetic. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant Init.Nat.sub => "(fun x y -> if x <= y then 0 else x - y)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant List.length => "Stdlib.List.length".
Extract Inlined Constant List.firstn => "Stdlib.List.take".
Extract Inlined Constant List.rev => "Stdlib.List.rev".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "librarian_observation_laws.ml"
  decide checked
  reconcile
  admission
  covers exact_tail with_history
  may_fold
  inventory_read
  inherit_origin may_vanish
  witnessed covered_after
  Front.start Front.reached Front.inspect Front.anchor Front.behind Front.resolve
  Front.joins
  Turn.send
  Turn.working_state
  standalone
  Counts.foreign Counts.select
  Generation.next Generation.contains
  Counters.decide Counters.increment
  Recovery.possible Recovery.decide Recovery.candidate
  Replay.keep Replay.previous Replay.compare
  LegacyFold.exits.
