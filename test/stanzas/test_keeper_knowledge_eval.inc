(test
 (name test_keeper_knowledge_eval)
 (modules test_keeper_knowledge_eval)
 (deps ../benchmarks/keeper_knowledge/contract.json)
 (libraries alcotest yojson unix keeper_knowledge_lib))
