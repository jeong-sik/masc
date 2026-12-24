; One patch walk over a real runtime lane: the declared lookup reaches the
; model that answers, a candidate that cannot carry it is passed over, and the
; lane ends as refused only when every candidate refused. A review on a real
; lane: the verdict call, then a turn closed with nothing said. The review
; message reads its wording from config/prompts through DUNE_SOURCEROOT, so
; that directory is a dependency. The providers are loopback HTTP fixtures,
; and the official clients are scripts that exit as soon as they start.

(test
 (name test_keeper_patch_walk_lane)
 (modules test_keeper_patch_walk_lane)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries
  exact_output_fixture
  masc
  masc_test_deps
  masc.keeper_runtime
  masc.patchbay
  masc.patchbay_stage
  masc.patch_walk_laws))
