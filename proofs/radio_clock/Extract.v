(** Durations are nonnegative seconds, so [nat] becomes [int]. The proof-only
    enumeration stays out of the extracted module. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRadioClock Require Import RadioClockLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant Init.Nat.sub =>
  "(fun a b -> if a <= b then 0 else a - b)".
Extract Inlined Constant PeanoNat.Nat.div =>
  "(fun a b -> if b = 0 then 0 else a / b)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_clock_laws.ml" clock timed_slot all_reasons explanations material_mismatch
  deadline song_limit song_end clip_goes_first booked_after request_start reserves world_of
  station_sound unmarked book_sound stage_audio.
