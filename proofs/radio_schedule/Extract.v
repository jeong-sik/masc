(** Pure decision extraction for a radio station's schedule.
    Hours and minutes are nonnegative integers, so [nat] extracts to OCaml
    [int] with clamped subtraction. Names are an OCaml [string]. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioSchedule Require Import RadioScheduleLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.mul => "( * )".
Extract Inlined Constant Init.Nat.sub => "(fun a b -> if a <= b then 0 else a - b)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_schedule_laws.ml"
  show_at schedule_ok host_during host_at double_booked panel_during popped_up
  retimed minutes_ok replacing target editor.
