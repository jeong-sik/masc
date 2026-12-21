From Stdlib Require Import ExtrOcamlBasic.
From MascLaneHostProgress Require Import LaneHostProgressLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "lane_host_progress_laws.ml" advance take refresh_dependents.
