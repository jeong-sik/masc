(** ExtrOcamlBasic maps bool, list, and option to OCaml's own types with the
    same constructors. Disabling Extraction Optimize preserves explicit
    constructor branches so the extracted module compiles without fragile-match
    warnings under MASC's [-w +4+32+69 -warn-error +a] policy. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascEventQueueTransition Require Import EventQueueTransitionLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
(* Stored and Failed are the two branches of the adapter's OCaml result. *)
Extract Inductive Handoff.outcome => "result" [ "Ok" "Error" ].
Extraction "keeper_event_queue_transition_laws.ml"
  all_transition_kinds
  all_prior_disposition_kinds
  replay_decide
  all_count_classes
  stimuli_decide
  selection_decide
  validate_decide
  Verdict.observe Verdict.combine Verdict.decide BoardDelivery.route BoardDelivery.recover
  Admission.available Admission.held
  Checkpoint.confirm
  Coverage.classify Coverage.may_retire
  Retained.combine Retained.lookup
  Publication.plan
  Receipt.route
  Occurrence.select Occurrence.restore
  TransferOwner.accepts
  Handoff.authorize Handoff.deliver
  Destination.same_key Destination.decide
  ReturnedVerdict.route
  VerdictArchive.store VerdictArchive.route
  Generation.select Generation.ordinary Generation.walk Generation.linked Generation.retired
  Generation.address Generation.retained Generation.reissue
  Generation.evidence Generation.resume
  Observation.reusable Observation.resolve
  TransferAdmission.plan
  Restoration.decide
  Claim.claim
  WakeBatch.select WakeBatch.should_signal
  VerdictProducer.classify VerdictProducer.resolve VerdictProducer.admissible.
