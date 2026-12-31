(test
 (name test_keeper_skill_catalog_block)
 (modules test_keeper_skill_catalog_block)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries
  alcotest
  masc
  masc.skill_config
  masc.skill_reference
  masc.skill_snapshot
  masc_test_deps))
