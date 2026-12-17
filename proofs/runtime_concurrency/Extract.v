From Stdlib Require Import ExtrOcamlBasic.
From MascRuntimeConcurrency Require Import RuntimeConcurrencyLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "runtime_concurrency_laws.ml"
  all_switch_resolutions
  resolve_switch_source
  resolve_switch_lazy fork_switch
  all_claim_holders
  all_claim_actors
  holder_of_actor
  try_claim_holder
  claim_at claim_raised settle_slot check_wait
  all_abandon_decisions
  decide_owner_abandon
  all_stale_origins
  all_unfinished_unit
  all_stale_restore_unit
  decide_stale_restore.
