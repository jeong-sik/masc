(** The host asks these three about Slack's answer before it puts a post to a
    judge. ExtrOcamlBasic loads the extraction plugin. Disabling Extraction
    Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascSlackAudience Require Import SlackAudienceLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "slack_audience_laws.ml"
  kind_of other_organizations with_owner.
