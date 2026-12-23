(** ExtrOcamlBasic maps bool, list, option, and pairs to OCaml's own types
    with the same constructors. Disabling Extraction Optimize preserves
    explicit constructor branches so the extracted module compiles without
    fragile-match warnings under MASC's [-w +4+32+69 -warn-error +a] policy.
    The observation type and the declarative cell exist only for the proofs
    and are not extracted. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascRuntimeStanding Require Import RuntimeStandingLaws.

Extract Inlined Constant List.rev_append => "Stdlib.List.rev_append".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "runtime_standing_laws.ml"
  all_attempt_failures
  all_causes
  all_states
  all_demotions
  CandidateOrder.order
  all_until_bys
  attempt_failure_cause
  scope_rest_cause_cause
  no_account_facts
  account_cause
  empty_cell
  note_rate_limit
  note_failed_attempt
  clear_before_answered_attempt
  note_success
  note_answered
  observe
  rate_rest
  rate_rest_at
  scope_rest_at
  deferral
  path_release
  failed_attempt_demotion
  demotion_at
  runtime_standing
  is_state
  account_standing
  earlier
  next_change
  Publication.quota_deadline
  Publication.eligible Publication.extend Publication.latest Publication.release Publication.floor_released
  Waits.add Waits.active Waits.clear Waits.project Waits.display
  Exact.stated Exact.place Exact.all_resting
  Walk.offer Walk.after_visit Walk.stays_open
  ModelPool.project ModelPool.next.
