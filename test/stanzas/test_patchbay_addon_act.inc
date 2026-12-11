; A patch cable into an add-on's in.act through the real engine, runtime, Lane
; add-on runtime and receipt ledger, with only the worker replaced.
(test
 (name test_patchbay_addon_act)
 (modules test_patchbay_addon_act)
 (libraries goal_measure_fixture masc.goal_measure masc_test_deps masc.patchbay
  masc.patchbay_stage masc.patchbay_addon masc.patchbay_fusion masc.fusion_core mcp_protocol digestif eio eio_main yojson unix))
