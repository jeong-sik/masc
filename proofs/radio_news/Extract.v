(** Pure decision extraction for the newsroom of a radio station.
    Instants are nonnegative integers, so [nat] extracts to OCaml [int]. Names
    and headlines are an OCaml [string]. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioNews Require Import RadioNewsLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant Init.Nat.add => "(+)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_news_laws.ml"
  moves airs stops seen retires follows gives_up offered one_each recommended
  judges edition joins station_words reading_for
  current_notice as_aired for_script.
