; A proof verdict reaches the Goal review run that produced it, a Goal pages
; through only its own review runs, and a run the registry no longer holds
; reads null.
(test
 (name test_graphql_goal_verification_run_links)
 (modules test_graphql_goal_verification_run_links)
 (libraries masc_test_deps masc.goal_measure))
