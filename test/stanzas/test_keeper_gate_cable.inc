; A call that a patch's tool cable takes from the Gate mode: who answers it, and
; what its Keeper is told when it does not run. The wording is read from
; config/prompts through DUNE_SOURCEROOT, so that directory is a dependency. A
; fixture stands in for the judge's models. No network.

(test
 (name test_keeper_gate_cable)
 (modules test_keeper_gate_cable)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries
  masc
  masc.keeper_approval
  masc_test_deps
  tool_cable_fixture
  masc.patch_walk_store))
