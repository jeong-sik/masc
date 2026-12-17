From Stdlib Require Import ExtrOcamlBasic.
From MascWriterProgress Require Import WriterProgressLaws.

(* Counts and offsets have been validated before arithmetic. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant Init.Nat.sub => "(fun x y -> if x <= y then 0 else x - y)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant List.rev => "Stdlib.List.rev".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "librarian_progress_laws.ml"
  alarms level
  Pulse.changed
  Completion.resolve
  Advance.confirm Advance.take
  Molt.bottom Molt.vacant Molt.join Molt.offer Molt.recover
  Schedule.schedule
  LaneChange.replaced LaneChange.wide
  Head.last
  LaneChange.same_lane
  Head.retain
  Handoff.send Handoff.take Handoff.seal Handoff.carry Handoff.seed
  Dispatch.pending.
