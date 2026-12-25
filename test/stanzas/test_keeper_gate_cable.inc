; A call that a patch's tool cable took from the Gate mode: what its Keeper is
; told when the call does not run. The wording is read from config/prompts
; through DUNE_SOURCEROOT, so that directory is a dependency. No network.

(test
 (name test_keeper_gate_cable)
 (modules test_keeper_gate_cable)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries
  masc
  masc_test_deps
  masc.patch_walk_laws
  masc.patch_walk_store
  masc.patchbay
  masc.tool_cable_laws))
