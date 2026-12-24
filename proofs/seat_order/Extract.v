From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascSeatOrder Require Import SeatOrderLaws.

(* Waiters in memory have a representable count. Use the native
   tail-recursive traversals when the newest half of a line is turned. *)
Extract Inlined Constant List.length => "Stdlib.List.length".
Extract Inlined Constant List.rev_append => "Stdlib.List.rev_append".
Extract Inlined Constant List.app => "Stdlib.List.append".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "seat_order_laws.ml" open_seats seat_is_free take_free_seat join leave
  give_back set_allowance waiting_count.
