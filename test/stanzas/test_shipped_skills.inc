(test
 (name test_shipped_skills)
 (modules test_shipped_skills)
 (deps
  (source_tree ../skills))
 (libraries masc_test_deps masc.skill_snapshot_service masc.skill_config masc.agent_core eio_main))
