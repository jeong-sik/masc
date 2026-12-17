From Stdlib Require Import ExtrOcamlBasic.
From MascVerificationReport Require Import VerificationReportLaws.

(* OCaml validates nonnegative inputs. Arithmetic is bounded before extraction. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant List.rev => "Stdlib.List.rev".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "verification_report_laws.ml"
  review
  Publication.prepare Publication.finish
  Refresh.decide
  Reply.accepts.
