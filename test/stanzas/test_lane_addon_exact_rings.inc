; What a request that no lane table answers does from one run to the next: the
; ring it sends, the walks it waits for and what is kept of them. The two calls
; of the Patchbay are the test's. Real files in temporary directories. No network.

(test
 (name test_lane_addon_exact_rings)
 (modules test_lane_addon_exact_rings)
 (libraries
  masc
  masc.patch_walk_laws
  masc.patch_walk_store
  masc_test_deps
  alcotest
  eio_main
  yojson
  unix))
