; An add-on's exact request sent out as an event, through the server's own
; reading of the patches, engine and walk host, and what the host then reads of
; the walks that hold it. Every walk is held by a receipt the test wrote, so no
; model is asked. Real files in temporary directories. No network.

(test
 (name test_patchbay_exact_ring)
 (modules test_patchbay_exact_ring)
 (libraries
  masc
  masc_test_deps
  masc.keeper_runtime
  masc.patch_walk_laws
  masc.patch_walk_store
  masc.patchbay
  masc.patchbay_stage
  alcotest
  eio
  eio_main
  unix))
