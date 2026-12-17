; Patchbay_jack_rings.can_ring answers every out port: an observer's jacks as
; Patchbay_producer.produces does, a utility's outputs as ringing, and an
; add-on's jacks only for an add-on the server runs.
(test
 (name test_patchbay_jack_rings)
 (modules test_patchbay_jack_rings)
 (preprocess
  (pps ppx_enumerate))
 (libraries alcotest masc.patch_walk_laws masc.patchbay masc.patchbay_stage))
