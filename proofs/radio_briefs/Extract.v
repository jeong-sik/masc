(** Pure decision extraction for what a radio programme's team prepares. Numbers
    are nonnegative integers, so [nat] extracts to OCaml [int]. Names of
    programmes, people and requests are OCaml [string]s. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioBriefs Require Import RadioBriefsLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_briefs_laws.ml"
  current last_number plan_of commission save songs_first is_a_part asked_now
  asked_before occurrence assignment editor_line active_desk open_to_edit unavailable
  planning production_day still_ahead in_day consult remind progress
  may_read_brief include_guest.
