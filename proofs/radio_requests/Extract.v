(** Pure decision extraction for the requests of a radio station's listeners.
    Instants and places are nonnegative integers, so [nat] extracts to OCaml
    [int]. Ids and names are an OCaml [string]. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioRequests Require Import RadioRequestsLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_requests_laws.ml"
  unanswered holds_airtime has_room refuses outcome settles aired carries
  before respond.
