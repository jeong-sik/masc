; The walk a patch cable starts, with a stand-in walk run: the text it is
; given, its receipt, stored answer and call record, the cables its end goes
; out on, and the cables that wait for a later send. Real files in temporary
; directories. No network.

(test
 (name test_patchbay_walk_host)
 (modules test_patchbay_walk_host)
 (libraries
  masc
  masc_test_deps
  masc.keeper_runtime
  masc.patch_walk_laws
  masc.patch_walk_store
  masc.patchbay
  masc.patchbay_stage))
