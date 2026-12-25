(test
 (name test_server_dashboard_runtime_observables)
 (modules test_server_dashboard_runtime_observables)
 (libraries masc masc_test_graphql masc.auth masc_types masc.otel_metrics masc.agent_core.llm_provider yojson unix alcotest))
