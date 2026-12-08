; A patch cable into an add-on's in.act through the real engine, runtime, Lane
; add-on runtime and receipt ledger, with only the worker replaced.
(test
 (name test_patchbay_addon_act)
 (modules test_patchbay_addon_act)
 (libraries masc_test_deps masc.patchbay masc.patchbay_stage masc.patchbay_addon eio eio_main yojson unix))
