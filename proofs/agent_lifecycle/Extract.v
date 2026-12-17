From Stdlib Require Import ExtrOcamlBasic.
From MascAgentLifecycle Require Import AgentLifecycleLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extract Inductive Input.result => "result" [ "Ok" "Error" ].
Extraction "agent_lifecycle_laws.ml"
  decide terminal successors
  Snapshot.prefer Snapshot.owner
  Recovery.route
  Invocation.current_trace Invocation.event_id Invocation.settle
  Input.settle Input.commit Input.accept
  Slot.change
  Handoff.validate
  Fork.evidence Fork.view
  Authority.permitted Authority.destination
  Prompt.verify.
