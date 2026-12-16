; One patch walk over a real runtime lane: the declared lookup reaches the
; model that answers, a candidate that cannot carry it is passed over, and the
; lane ends as refused only when every candidate refused. The providers are
; loopback HTTP fixtures, and the official clients are scripts that must never
; start.

(test
 (name test_keeper_patch_walk_lane)
 (modules test_keeper_patch_walk_lane)
 (libraries
  exact_output_fixture
  masc
  masc_test_deps
  masc.keeper_runtime
  masc.patchbay
  masc.patchbay_stage
  masc.patch_walk_laws))
