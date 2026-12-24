(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -w +33+37 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascKeeperHeartbeat Require Import KeeperHeartbeatLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_heartbeat_laws.ml"
  all_sender_kinds
  all_input_kinds
  all_stimulus_wake_policies
  all_completion_authority_kinds
  all_idle_backoff_stages
  all_idle_activities
  sender_of_authority
  stimulus_wake_policy_of
  task_verdict_wake_policy
  cancellation_wake_policy
  effective_idle_stage
  next_self_wake_stage.
