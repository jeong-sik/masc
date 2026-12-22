(rule
 (alias runtest-test_keeper_knowledge_judge)
 (deps test_keeper_knowledge_judge.py keeper_knowledge_eval.exe ../benchmarks/keeper_knowledge/contract.json)
 (action
  (run python3 %{dep:test_keeper_knowledge_judge.py}
   --binary %{dep:keeper_knowledge_eval.exe}
   --contract %{dep:../benchmarks/keeper_knowledge/contract.json})))

(alias
 (name runtest)
 (deps (alias runtest-test_keeper_knowledge_judge)))
