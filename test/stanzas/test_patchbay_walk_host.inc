; The walk a patch cable starts, with stand-in model runs under the server's
; walk run: the text it is given, its receipt, stored answer and call record,
; the review of a walk that names a reviewer, the cables its end goes out on,
; and the cables that wait for a later send. What a reviewer is told reads
; its wording from config/prompts through DUNE_SOURCEROOT, so that directory
; is a dependency. Real files in temporary directories. No network.

(test
 (name test_patchbay_walk_host)
 (modules test_patchbay_walk_host)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries
  masc
  masc_test_deps
  masc.keeper_runtime
  masc.outside_text_laws
  masc.patch_walk_laws
  masc.patch_walk_store
  masc.patchbay
  masc.patchbay_task_input
  masc.patchbay_stage))
