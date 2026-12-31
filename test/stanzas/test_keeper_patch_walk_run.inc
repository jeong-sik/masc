; One run of a patch walk with a stand-in model run: the declared lookups,
; the system prompt, the owner and input that pair, the pool
; that makes a run wait, the run base removed on every way out, and how a
; refusal ends. The memory block a walk is given reads its wording from
; config/prompts through DUNE_SOURCEROOT, so that directory is a dependency.
; Real files in temporary directories. No network.

(test
 (name test_keeper_patch_walk_run)
 (modules test_keeper_patch_walk_run)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries
  masc
  masc_test_deps
  masc.keeper_runtime
  masc.patchbay
  masc.patchbay_stage
  masc.patch_walk_laws
  masc.url_text))
