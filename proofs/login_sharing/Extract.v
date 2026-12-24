(** The server calls these when Keepers share a login, when a login is stored
    or taken off, and when a call renews its token. The files and the worlds of
    the proofs stay out of the extracted module. Disabling Extraction Optimize
    keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascLoginSharing Require Import LoginSharingLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "login_sharing_laws.ml"
  to_share
  to_log_in
  to_take_off
  standing_of
  keeps_answer
  to_renew
  session_goes_on
  share_steps
  replace_steps
  join_steps
  leave_steps
  delete_steps.
