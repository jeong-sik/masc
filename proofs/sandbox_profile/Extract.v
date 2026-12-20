(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascSandboxProfile Require Import SandboxProfileLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extract Inductive sum => "result" [ "Ok" "Error" ].
Extraction "keeper_sandbox_profile_laws.ml"
  all_sandbox_profiles
  all_network_modes
  all_observation_runs
  default_observation_run
  default_network_mode_for_profile
  observation_run_rejection
  network_mode_rejection
  command_is_offline
  runs_in_disposable_guest
  tree_location_of_profile
  Evidence.select
  Evidence.choose_review.
