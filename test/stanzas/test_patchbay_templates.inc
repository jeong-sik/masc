; The patch templates this build ships read and save as patches do, start
; every cable from a jack that rings, are not seeded into a workspace, and
; are offered on Query.patchbay. make-and-review is walked through the
; routing engine.
(test
 (name test_patchbay_templates)
 (modules test_patchbay_templates)
 (libraries masc_test_deps masc.patchbay masc.patchbay_stage unix))
