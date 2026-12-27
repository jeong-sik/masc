(** Pure decision extraction for a radio station's shifts.
    Instants are nonnegative integers, so [nat] extracts to OCaml [int]. Ids,
    names and texts are an OCaml [string]. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioShifts Require Import RadioShiftsLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant Init.Nat.add => "(+)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_shifts_laws.ml"
  elsewhere booked with_status moved follows on_duty over outstanding observes
  held_at released answered lapsed asked_already relief_from
  may_cover presents tidied entering opened to_book to_accept to_decline to_release
  listed participant authority closing to_cue preparing incoming private_line after_reading
  at_handover available_for_relief choose_relief.
