(** The browser worker calls these. Space ids are nonnegative integers, so [nat]
    extracts to OCaml [int]. [answers] and [serves] put one start together for
    the proofs and stay out of the extracted module. Disabling Extraction
    Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascBrowserSpace Require Import BrowserSpaceLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "browser_space_laws.ml"
  an_agents
  looked
  before_opening
  to_open
  by_name
  other_than_asked
  where_it_lives
  to_claim
  is_claimed
  open_again.
