From Stdlib Require Import ExtrOcamlBasic.
From MascTurnDelivery Require Import TurnDeliveryLaws.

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
Extraction "librarian_delivery_laws.ml"
  select pending
  successful_after
  same_line tail_check dispatch
  confirm
  confirm_window
  recover
  still_lost
  seal_position
  ends_range conversation_of shown_work
  number_after move allows_pass allows_restart
  item_advanced
  resolve
  reconcile.
