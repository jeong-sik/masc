(test
 (name test_panel_judge_response_evidence_walk)
 (modules test_panel_judge_response_evidence_walk)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries masc_test_deps masc masc.panel_core masc.fs_compat masc.string_util
   masc.masc_eio_context))
