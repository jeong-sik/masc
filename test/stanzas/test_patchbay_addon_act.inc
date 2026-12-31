; A patch cable into an add-on's in.act through the real engine, runtime, Lane
; add-on runtime and receipt ledger. A loopback TLS receiver checks a signed
; outbound POST through the production HTTP pool.
(test
 (name test_patchbay_addon_act)
 (modules test_patchbay_addon_act)
 (libraries goal_measure_fixture masc.goal_measure masc_test_deps masc.patchbay masc.string_util
  masc.patchbay_stage masc.patchbay_task_input masc.patchbay_addon masc.patchbay_panel_evidence masc.panel_core masc_schedule masc.server mcp_protocol digestif eio eio_main gluten httpun
  bigstringaf tls ptime yojson unix))
