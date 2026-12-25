(test
 (name test_runtime_claude_code)
 (modules
   test_runtime_claude_code
   test_runtime_claude_code_admission
   test_runtime_claude_code_calls
   test_runtime_claude_code_fixture
   test_runtime_claude_code_frames
   test_runtime_claude_code_launch
   test_runtime_claude_code_mcp
   test_runtime_claude_code_terminal)
 (deps fixtures/claude_code/cc-2.1.280-two-request-turn.jsonl)
 (libraries masc masc.runtime masc_test_deps))

(rule
 (alias runtest-test_runtime_claude_code_response_delivery)
 (action (run %{exe:test_runtime_claude_code.exe} test "response delivery")))
