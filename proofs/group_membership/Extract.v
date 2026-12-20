(** Only the decision is extracted. The protocol model and the lock order
    stay proof-only. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascGroupMembership Require Import GroupMembershipLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "group_membership_laws.ml" keeper_up_edit declaration_edit group_to_check result.
