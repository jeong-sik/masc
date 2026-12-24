(** Pure decision extraction for radio recording matching.
    Durations, ranks, and thresholds are nonnegative integers, so [nat]
    extracts to OCaml [int] with clamped subtraction. Text is an OCaml
    [string]. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioRecording Require Import RadioRecordingLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant Init.Nat.sub => "(fun a b -> if a <= b then 0 else a - b)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_recording_laws.ml"
  is_derivative_only is_unplugged_equivalent same_editions editions_compatible
  choose_pure_noise_repair cross_script_pair default_thresholds abs_diff
  decide_candidate tier_order pref_order channel_order has_isrc_order better_or_equal better_match select_winner
  settle_pair
  isrc_of pieces artist_and_song plan_for choose_recording settle_services
  untagged_title.
