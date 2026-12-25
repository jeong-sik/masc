; Every jack a patchbay producer rings is Patchbay_producer.produces, and every
; jack it produces is rung by some producer, as the routing engine decides.
(test
 (name test_patchbay_producer)
 (modules test_patchbay_producer)
 (libraries alcotest masc.agent_core.digest masc.failure_progress_laws
  masc.patch_walk_laws masc.patch_walk_store masc.patchbay
  masc.patchbay_stage))
