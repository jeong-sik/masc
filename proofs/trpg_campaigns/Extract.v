(** Campaign numbers and counts are small whole numbers, so [nat] becomes
    [int]. The proofs stay out of the extracted module; the Add-on's steps,
    the next-campaign decision and the points go in. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascTrpgCampaigns Require Import TrpgCampaignsLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "trpg_campaigns_laws.ml" step number next_number opens_next designs_next state_opens_next count score.
