(test
 (name test_keeper_tool_dispatch_runtime)
 (modules
   test_keeper_tool_dispatch_runtime
   test_keeper_tool_dispatch_runtime_approvals
   test_keeper_tool_dispatch_runtime_calls
   test_keeper_tool_dispatch_runtime_fixture
   test_keeper_tool_dispatch_runtime_frozen
   test_keeper_tool_dispatch_runtime_gate
   test_keeper_tool_dispatch_runtime_publication
   test_keeper_tool_dispatch_runtime_storage
   test_keeper_tool_dispatch_runtime_surfaces
   test_keeper_tool_dispatch_runtime_turns)
 (deps
  ../bin/masc_native_addon_launcher.exe
  (source_tree %{workspace_root}/config/prompts))
 (libraries masc.goal_measure
  masc.keeper_approval
  mtime
  mtime.clock.os
  sandbox_read_fixture
  machine_worker_fixture
  masc_test_deps
  tool_cable_fixture
  masc.keeper_chat_operations
  masc.keeper_execution_scope
  masc.keeper_registry
  masc.keeper_runtime
  masc.gate
  fs_compat_test_support
  ; Surface reads outside a turn work for the proved laws' Nobody.
  masc.outside_text_laws
  masc.skill_config
  masc.skill_snapshot))

(rule
 (alias runtest-test_keeper_result_scope_dispatch)
 (action (run %{exe:test_keeper_tool_dispatch_runtime.exe} test "peer_delegate_schema")))

(test
 (name test_keeper_registered_dispatch)
 (modules test_keeper_registered_dispatch)
 (libraries masc_test_deps))

(test
 (name test_keeper_wiki_dispatch)
 (modules test_keeper_wiki_dispatch)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries masc_test_deps masc.keeper_runtime masc.keeper_registry))
