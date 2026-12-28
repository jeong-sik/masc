(** Pure decision extraction for what a radio station does with a search for
    songs. A number of songs is a nonnegative integer, so [nat] extracts to
    OCaml [int]. A service, a song and what its recordings are kept under are
    whatever the station uses for them. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRadioSearches Require Import RadioSearchesLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_searches_laws.ml" asked listed choices first_known
  chart_page chart_song numbered candidates alternating unchanged same_queue.
