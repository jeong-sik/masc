; Query.keeperAsks and Query.scheduledAutomation contract, authorization,
; cursor pagination, payload definitions, and fail-closed tests.
(test
 (name test_graphql_gate)
 (modules test_graphql_gate)
 (libraries masc_test_deps masc_schedule))
