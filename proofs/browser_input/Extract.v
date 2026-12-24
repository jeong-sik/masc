(** The browser worker calls these. Step numbers and Space ids are nonnegative
    integers, so [nat] extracts to OCaml [int]. The commands and their histories
    stay out of the extracted module. Disabling Extraction Optimize keeps every
    constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascBrowserInput Require Import BrowserInputLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "browser_input_laws.ml"
  answer_of_said
  answer_of_error
  judge
  heard
  at_first
  begin_holding
  says_settled
  settle.
