(test
 (name test_runtime_models_edit)
 (modules test_runtime_models_edit)
 (libraries alcotest astring eio_main yojson masc.runtime masc.keeper_registry
  masc.string_util masc.toml_line_editor masc.agent_core.llm_provider))
