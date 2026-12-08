; Every jack a patchbay producer rings is Patchbay_producer.produces, and every
; jack it produces is rung by some producer, as the routing engine decides.
(test
 (name test_patchbay_producer)
 (modules test_patchbay_producer)
 (libraries alcotest masc.patchbay masc.patchbay_stage))
