(** The add-on workers that keep requests call these. Sizes are bytes of one
    reply, so [nat] extracts to OCaml [int]. [happens] and [pages] put calls and
    pages together for the proofs and stay out of the extracted module.
    Disabling Extraction Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascKeptRequests Require Import KeptRequestLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant Init.Nat.add => "(+)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant List.filter => "Stdlib.List.filter".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "kept_request_laws.ml"
  first_step
  after_write
  page.
